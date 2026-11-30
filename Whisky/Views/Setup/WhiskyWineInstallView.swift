//
//  WhiskyWineInstallView.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import AppKit
import SwiftUI
import WhiskyKit

struct WhiskyWineInstallView: View {
    @State var installing: Bool = true
    @State private var installError: String?
    @State private var hasStartedInstallation: Bool = false
    @Binding var tarLocation: URL
    @Binding var path: [SetupStage]
    @Binding var showSetup: Bool
    /// Shared diagnostics recorder for the setup flow, capturing events across download and install stages.
    @Binding var diagnostics: WhiskyWineSetupDiagnostics
    /// The specific engine build being installed, such as an opt-in beta.
    /// `nil` for the engine the version feed names.
    var release: EngineRelease?
    /// Delay to show the success checkmark before dismissing setup.
    private static let installSuccessDelay: Duration = .seconds(2)

    var body: some View {
        VStack {
            VStack {
                Text("setup.whiskywine.install")
                    .font(.title)
                    .fontWeight(.bold)
                Text("setup.whiskywine.install.subtitle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let error = installError {
                    errorView(error: error)
                } else if installing {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .frame(width: 80)
                } else {
                    Image(systemName: "checkmark.circle")
                        .resizable()
                        .frame(width: 80, height: 80)
                        .foregroundStyle(.green)
                }
                Spacer()
            }
            Spacer()
        }
        .frame(width: 400, height: 200)
        .onAppear {
            // Guard against multiple onAppear calls from NavigationStack
            guard !hasStartedInstallation else { return }
            hasStartedInstallation = true
            startInstallation(
                startLogMessage: "Entered install stage",
                finishLogMessage: "Install finished (installer returned)"
            )
        }
    }

    @MainActor
    private func proceed() {
        showSetup = false
    }

    private func errorView(error: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "xmark.circle")
                .resizable()
                .foregroundStyle(.red)
                .frame(width: 80, height: 80)
                .padding(.bottom, 8)
            Text(error)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            diagnosticsButtons(error: error)
            retryButtons()
        }
        .padding()
    }

    private func diagnosticsButtons(error: String) -> some View {
        HStack(spacing: 12) {
            Button("setup.whiskywine.copyDiagnostics") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    diagnostics.reportString(stage: "install", error: error),
                    forType: .string
                )
            }
            .buttonStyle(.bordered)

            Button("open.logs") {
                WhiskyApp.openLogsFolder()
            }
            .buttonStyle(.bordered)
        }
    }

    private func retryButtons() -> some View {
        HStack(spacing: 12) {
            Button("setup.retry") {
                guard !installing else { return }
                installError = nil
                installing = true
                startInstallation(
                    startLogMessage: "Install started (retry)",
                    finishLogMessage: "Install finished (retry)"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(installing)

            Button("setup.quit") {
                showSetup = false
            }
            .buttonStyle(.bordered)
        }
    }

    private func startInstallation(startLogMessage: String, finishLogMessage: String) {
        Task {
            let attemptStartedAt = Date()
            let attemptNumber = diagnostics.installAttempts.count + 1
            diagnostics.installFinishedAt = nil
            diagnostics.installStartedAt = attemptStartedAt
            diagnostics.record("Install attempt \(attemptNumber) started")
            diagnostics.record(startLogMessage)

            let capturedTarURL = tarLocation
            diagnostics.record("Invoking WhiskyWineInstaller.install(from:) in detached task")
            let outcome = await Self.performInstall(tarball: capturedTarURL, release: release)
            let isInstalled = outcome.installed
            if case let .failure(_, _, diagnosticMessage?) = outcome {
                diagnostics.record("Install failed: \(diagnosticMessage)")
            }
            let installStatus = isInstalled ? "installed" : "not installed"
            diagnostics.record(
                "Detached WhiskyWineInstaller.install(from:) task completed: \(installStatus)"
            )
            let attemptFinishedAt = Date()
            diagnostics.installFinishedAt = attemptFinishedAt
            diagnostics.recordInstallAttempt(
                startedAt: attemptStartedAt,
                finishedAt: attemptFinishedAt,
                succeeded: isInstalled
            )
            let attemptResult = isInstalled ? "success" : "failed"
            diagnostics.record("Install attempt \(attemptNumber) finished (\(attemptResult))")
            diagnostics.record(finishLogMessage)
            installing = false
            applyInstallOutcome(outcome)
            guard isInstalled else { return }
            // Only cleanup tarball after verified successful installation
            // This preserves it for retry attempts if installation fails
            WhiskyWineInstaller.cleanupTarball(at: capturedTarURL)
            if release != nil {
                // A named release downloads into a folder of its own, so drop that folder too.
                try? FileManager.default.removeItem(at: capturedTarURL.deletingLastPathComponent())
            }
            // The install may have brought D3DMetal with it (a stored GPTK
            // payload redeploys), which lets Steam bottles off bottle-wide DXVK.
            BottleVM.shared.migrateLauncherBackends()
            try? await Task.sleep(for: Self.installSuccessDelay)
            proceed()
        }
    }

    private var archiveSource: Telemetry.ArchiveSource? {
        diagnostics.archiveSource.flatMap(Telemetry.ArchiveSource.init(rawValue:))
    }

    /// Reports the funnel event and sets the user-facing error state.
    @MainActor
    private func applyInstallOutcome(_ outcome: InstallOutcome) {
        switch outcome {
        case .success:
            Telemetry.capture(.runtimeInstallSucceeded(source: archiveSource))
            installError = nil
        case let .failure(reason, message, _):
            Telemetry.capture(.runtimeInstallFailed(reason: reason, source: archiveSource))
            if let message {
                installError = String(
                    format: String(localized: "setup.whiskywine.error.installFailed.detail"),
                    Self.shortened(message)
                )
            } else {
                installError = String(localized: "setup.whiskywine.error.installFailed")
            }
        }
    }

    /// Outcome of an install attempt. The failure case carries the coarse
    /// telemetry reason (decided where the error is known), an optional
    /// user-facing message, and the same message in English for the
    /// diagnostics report; illegal combinations are unrepresentable.
    private enum InstallOutcome {
        case success
        case failure(reason: Telemetry.InstallFailureReason, message: String?, diagnosticMessage: String?)

        var installed: Bool {
            if case .success = self {
                return true
            }
            return false
        }
    }

    /// Runs the install and post-install verification off the main actor,
    /// keeping the plist read off the main thread.
    private static func performInstall(tarball: URL, release: EngineRelease?) async -> InstallOutcome {
        await Task.detached {
            do {
                try WhiskyWineInstaller.install(from: tarball)
                guard WhiskyWineInstaller.isWhiskyWineInstalled() else {
                    // The installer checks the extracted runtime before swapping
                    // it in, so this only trips if it changed on disk since.
                    return .failure(reason: .runtimeIncomplete, message: nil, diagnosticMessage: nil)
                }
                // The engine plist stamps only major.minor.patch, so a beta
                // reads like the stable build it may become. The record is how
                // Settings knows it is a beta and offers the way back. The
                // engine itself installed, so a failed write is not a failed
                // install.
                if let release, release.version.isPreRelease {
                    try? BetaEngine.recordInstalled(release)
                }
                // The install replaced Libraries, so any deployed GPTK payload
                // went with it; the store outlives it and redeploys here.
                GPTKImporter.deployStoredPayloadIfCapable()
                return .success
            } catch {
                let reason = Self.failureReason(for: error)
                // Tar errors have an English form for the diagnostics report.
                let diagnosticMessage = (error as? TarError)?.diagnosticMessage ?? error.localizedDescription
                return .failure(
                    reason: reason,
                    message: error.localizedDescription,
                    diagnosticMessage: diagnosticMessage
                )
            }
        }.value
    }

    /// The coarse telemetry reason for an error thrown by the installer.
    private nonisolated static func failureReason(for error: Error) -> Telemetry.InstallFailureReason {
        switch error as? WhiskyWineInstallError {
        case .tarballNotFound:
            .tarballMissing
        case .runtimeIncomplete:
            .runtimeIncomplete
        case .restoreFailed, nil:
            .extractFailed
        }
    }

    /// Trims a possibly long, multi-line underlying error (e.g. raw `tar` output)
    /// down to a single short line for the install error message. The full text
    /// is preserved in the diagnostics report.
    private static func shortened(_ message: String, limit: Int = 200) -> String {
        let firstLine = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.count <= limit ? trimmed : String(trimmed.prefix(limit)) + "…"
    }
}
