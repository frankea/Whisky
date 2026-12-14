// swiftlint:disable file_length
//
//  ConfigView.swift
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

import os
import SwiftUI
import WhiskyKit

private let logger = Logger(subsystem: Bundle.whiskyBundleIdentifier, category: "ConfigView")

// swiftlint:disable:next type_body_length
struct ConfigView: View {
    @ObservedObject var bottle: Bottle
    @State private var buildVersion: String = ""
    @State private var retinaModeState: RetinaModeState = .unknown
    @State private var dpiConfig: Int = 96
    @State private var winVersionLoadingState: LoadingState = .loading
    @State private var buildVersionLoadingState: LoadingState = .loading
    @State private var retinaModeLoadingState: LoadingState = .loading
    @State private var dpiConfigLoadingState: LoadingState = .loading
    @State private var dpiSheetPresented: Bool = false
    @State private var showStabilityDiagnostics: Bool = false
    @State private var stabilityDiagnosticReport: String = ""
    @State private var exportPresentation: ExportPresentation?
    @State private var crashPresentation: BottleDiagnosisPresentation?
    @State private var isRepairingPrefix: Bool = false
    @State private var prefixRepairResult: PrefixRepairResult?
    @State private var gameConfigSnapshot: GameConfigSnapshot?
    @State private var showRevertConfirmation: Bool = false
    @State private var showTroubleshootingWizard: Bool = false
    @State private var hasActiveSession: Bool = false

    private let sessionStore = TroubleshootingSessionStore()

    private enum PrefixRepairResult: Identifiable {
        case success
        case failure(String)

        var id: String {
            switch self {
            case .success: "success"
            case let .failure(msg): "failure:\(msg)"
            }
        }
    }

    @AppStorage("wineSectionExpanded") private var wineSectionExpanded: Bool = true
    @AppStorage("performanceSectionExpanded") private var performanceSectionExpanded: Bool = true
    @AppStorage("launcherSectionExpanded") private var launcherSectionExpanded: Bool = false
    @AppStorage("inputSectionExpanded") private var inputSectionExpanded: Bool = false
    @AppStorage("dllOverrideSectionExpanded") private var dllOverrideSectionExpanded: Bool = false
    @AppStorage("cleanupSectionExpanded") private var cleanupSectionExpanded: Bool = false

    var body: some View {
        Form {
            WineConfigSection(
                bottle: bottle,
                isExpanded: $wineSectionExpanded,
                buildVersion: $buildVersion,
                retinaModeState: $retinaModeState,
                dpiConfig: dpiBinding,
                winVersionLoadingState: $winVersionLoadingState,
                buildVersionLoadingState: $buildVersionLoadingState,
                retinaModeLoadingState: $retinaModeLoadingState,
                dpiConfigLoadingState: $dpiConfigLoadingState,
                dpiSheetPresented: $dpiSheetPresented,
                onRetryBuildVersion: loadBuildName,
                onRetryRetinaMode: loadRetinaMode,
                onRetryDpi: loadDpi
            )
            LauncherConfigSection(
                bottle: bottle,
                isExpanded: $launcherSectionExpanded,
                onViewDiagnostics: { loadLatestDiagnosisAndView(onUnavailable: showStabilityReport) }
            )
            InputConfigSection(bottle: bottle, isExpanded: $inputSectionExpanded)
            GraphicsConfigSection(bottle: bottle)
            AudioConfigSection(bottle: bottle)
            DiscordConfigSection(bottle: bottle)
            ResolutionConfigSection(bottle: bottle)
            PerformanceConfigSection(bottle: bottle, isExpanded: $performanceSectionExpanded)
            DLLOverrideConfigSection(bottle: bottle, isExpanded: $dllOverrideSectionExpanded)
            DependencyConfigSection(bottle: bottle)
            gameConfigRevertSection
            gameConfigEnvironmentSection
            Section("Diagnostics") {
                Text("Analyze Wine crash output for troubleshooting guidance")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if hasActiveSession {
                    TroubleshootingEntryBanner(bannerType: .resumeSession) {
                        showTroubleshootingWizard = true
                    }
                }

                Button(String(localized: "troubleshooting.entry.startGuided")) {
                    showTroubleshootingWizard = true
                }

                Button("Export Diagnostic Report\u{2026}") {
                    loadLatestDiagnosisAndExport(onUnavailable: showStabilityReport)
                }
                .disabled(bottle.mostRecentlyDiagnosedProgram == nil)

                Button("View Latest Diagnosis") {
                    loadLatestDiagnosisAndView(onUnavailable: showStabilityReport)
                }
                .disabled(bottle.mostRecentlyDiagnosedProgram == nil)

                TroubleshootingHistoryView(
                    bottleURL: bottle.url,
                    programURL: nil
                )
            }
            Section("Stability") {
                Button("Generate Stability Diagnostics") {
                    showStabilityReport()
                }
                .help("Generates a bounded, privacy-safe report for issue triage.")

                Button {
                    Task {
                        isRepairingPrefix = true
                        defer {
                            bottle.clearWineUsernameCache()
                            isRepairingPrefix = false
                        }
                        do {
                            try await Wine.repairPrefix(bottle: bottle)
                            // Validate immediately after repair to confirm directories were created
                            let result = WinePrefixValidation.validatePrefix(for: bottle)
                            if result.isValid {
                                prefixRepairResult = .success
                            } else {
                                prefixRepairResult = .failure(
                                    String(localized: "config.repairPrefix.validationFailed")
                                )
                            }
                        } catch {
                            prefixRepairResult = .failure(error.localizedDescription)
                        }
                    }
                } label: {
                    HStack {
                        Text("config.repairPrefix")
                        if isRepairingPrefix {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.leading, 4)
                        }
                    }
                }
                .disabled(isRepairingPrefix)
                .help("config.repairPrefix.help")
            }
            CleanupConfigSection(bottle: bottle, isExpanded: $cleanupSectionExpanded)
        }
        .formStyle(.grouped)
        .animation(.whiskyDefault, value: wineSectionExpanded)
        .animation(.whiskyDefault, value: launcherSectionExpanded)
        .animation(.whiskyDefault, value: inputSectionExpanded)
        .animation(.whiskyDefault, value: performanceSectionExpanded)
        .animation(.whiskyDefault, value: dllOverrideSectionExpanded)
        .animation(.whiskyDefault, value: cleanupSectionExpanded)
        .sheet(isPresented: $showTroubleshootingWizard) {
            TroubleshootingWizardView(
                bottle: bottle,
                program: nil,
                entryContext: .bottleDiagnostics(bottleURL: bottle.url)
            )
        }
        .sheet(isPresented: $showStabilityDiagnostics) {
            DiagnosticsReportView(
                title: String(localized: "config.stability.report.title"),
                report: stabilityDiagnosticReport,
                defaultFilenamePrefix: "whisky-stability-diagnostics"
            )
        }
        // Both item-based: presenting on a flag while the content reads a
        // separate optional can build the sheet before the diagnosis lands.
        .sheet(item: $exportPresentation) { presentation in
            DiagnosticExportSheet(
                diagnosis: presentation.diagnosis,
                bottle: bottle,
                program: presentation.program,
                logFileURL: presentation.program.settings.lastLogFileURL
            )
        }
        .sheet(item: $crashPresentation) { presentation in
            DiagnosticsView(
                diagnosis: presentation.diagnosis,
                logText: presentation.logText,
                programName: presentation.program.name,
                bottleName: bottle.settings.name,
                timestamp: presentation.program.settings.lastDiagnosisDate ?? Date(),
                applyBottle: bottle,
                applyProgramURL: presentation.program.url,
                reportLogFileURL: presentation.logFileURL
            )
            .frame(minWidth: 600, minHeight: 400)
        }
        .alert(item: $prefixRepairResult) { result in
            switch result {
            case .success:
                Alert(
                    title: Text("config.repairPrefix.success"),
                    message: Text("config.repairPrefix.successMessage"),
                    dismissButton: .default(Text("button.ok"))
                )
            case let .failure(message):
                Alert(
                    title: Text("config.repairPrefix.failed"),
                    message: Text(message),
                    dismissButton: .default(Text("button.ok"))
                )
            }
        }
        .bottomBar {
            HStack {
                Spacer()
                Button("config.controlPanel") {
                    Task(priority: .userInitiated) {
                        do {
                            try await Wine.control(bottle: bottle)
                        } catch {
                            logger.error("Failed to launch control: \(error.localizedDescription)")
                        }
                    }
                }
                Button("config.regedit") {
                    Task(priority: .userInitiated) {
                        do {
                            try await Wine.regedit(bottle: bottle)
                        } catch {
                            logger.error("Failed to launch regedit: \(error.localizedDescription)")
                        }
                    }
                }
                Button("config.winecfg") {
                    Task(priority: .userInitiated) {
                        do {
                            try await Wine.cfg(bottle: bottle)
                        } catch {
                            logger.error("Failed to launch winecfg: \(error.localizedDescription)")
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("tab.config")
        .onAppear {
            winVersionLoadingState = .success

            loadBuildName()
            loadRetinaMode()
            loadDpi()

            gameConfigSnapshot = GameConfigSnapshot.load(from: bottle.url)
            hasActiveSession = sessionStore.hasActiveSession(for: bottle.url)
        }
        .onChange(of: bottle.settings.windowsVersion) { _, newValue in
            if winVersionLoadingState == .success {
                winVersionLoadingState = .loading
                buildVersionLoadingState = .loading
                Task(priority: .userInitiated) {
                    do {
                        try await Wine.changeWinVersion(bottle: bottle, win: newValue)
                        winVersionLoadingState = .success
                        bottle.settings.windowsVersion = newValue
                        loadBuildName()
                    } catch {
                        logger.error("Failed to change Windows version: \(error.localizedDescription)")
                        winVersionLoadingState = .failed
                    }
                }
            }
        }
    }

    /// The DPI the sheet edits. It writes from the setter rather than an
    /// `onChange(of: dpiConfig)`, because loading assigns `dpiConfig` too and
    /// that must not write the value it just read back to the registry.
    private var dpiBinding: Binding<Int> {
        Binding(
            get: { dpiConfig },
            set: { newValue in
                guard newValue != dpiConfig else { return }
                dpiConfig = newValue
                saveDpi(newValue)
            }
        )
    }

    private func saveDpi(_ dpi: Int) {
        Task(priority: .userInitiated) {
            dpiConfigLoadingState = .modifying
            do {
                try await Wine.changeDpiResolution(bottle: bottle, dpi: dpi)
                dpiConfigLoadingState = .success
            } catch {
                logger.error("Failed to change DPI resolution: \(error.localizedDescription)")
                dpiConfigLoadingState = .failed
            }
        }
    }
}

// MARK: - Loading Functions

extension ConfigView {
    func loadBuildName() {
        buildVersionLoadingState = .loading
        Task(priority: .userInitiated) {
            do {
                buildVersion = try await Wine.buildVersion(bottle: bottle) ?? ""
                buildVersionLoadingState = .success
            } catch {
                logger.error("Failed to load build version: \(error.localizedDescription)")
                buildVersionLoadingState = .failed
            }
        }
    }

    func loadRetinaMode() {
        retinaModeLoadingState = .loading
        Task(priority: .userInitiated) {
            do {
                let value = try await Wine.retinaMode(bottle: bottle)
                switch value {
                case .some(true):
                    retinaModeState = .enabled
                case .some(false):
                    retinaModeState = .disabled
                case .none:
                    retinaModeState = .unknown
                }
                retinaModeLoadingState = .success
            } catch {
                logger.error("Failed to get retina mode: \(error.localizedDescription)")
                retinaModeLoadingState = .failed
            }
        }
    }

    func loadDpi() {
        dpiConfigLoadingState = .loading
        Task(priority: .userInitiated) {
            do {
                // Wine.dpiResolution returns nil if the registry key doesn't exist (expected for
                // unedited DPI) or holds the 0 that older versions wrote here; Wine uses its default
                // of 96 for both. Nothing is written until the user picks a value. It throws only on
                // actual Wine/registry errors.
                dpiConfig = try await Wine.dpiResolution(bottle: bottle) ?? 96
                dpiConfigLoadingState = .success
            } catch {
                logger.error("Failed to load DPI resolution: \(error.localizedDescription)")
                dpiConfigLoadingState = .failed
            }
        }
    }
}

// MARK: - Game Config Revert

extension ConfigView {
    @ViewBuilder
    var gameConfigRevertSection: some View {
        if let snapshot = gameConfigSnapshot {
            Section(String(localized: "gameConfig.revert.title")) {
                HStack {
                    Image(systemName: "gamecontroller.fill")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        let timeAgo = snapshot.timestamp.formatted(
                            .relative(presentation: .named)
                        )
                        Text("gameConfig.revert.applied \(snapshot.appliedEntryId) \(timeAgo)")
                            .font(.callout)
                        if let verbs = snapshot.installedVerbs, !verbs.isEmpty {
                            Text(
                                "gameConfig.revert.verbsRemain \(verbs.joined(separator: ", "))"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                Button(role: .destructive) {
                    showRevertConfirmation = true
                } label: {
                    Text("gameConfig.revert.button")
                }
                .alert(
                    String(localized: "gameConfig.revert.confirm.title"),
                    isPresented: $showRevertConfirmation
                ) {
                    Button(
                        String(localized: "gameConfig.revert.confirm.revert"),
                        role: .destructive
                    ) {
                        revertGameConfig(snapshot)
                    }
                    Button("button.cancel", role: .cancel) {}
                } message: {
                    Text("gameConfig.revert.confirm.message")
                }
            }
        }
    }

    /// Environment variables applied game configurations keep for games that
    /// were not in the bottle yet, scoped to their executables. Programs that
    /// were there got the variables in their own settings instead.
    @ViewBuilder
    var gameConfigEnvironmentSection: some View {
        if !bottle.settings.gameConfigEnvironments.isEmpty {
            Section("gameConfig.environment.title") {
                ForEach(bottle.settings.gameConfigEnvironments) { record in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.title)
                                .font(.callout)
                            if !record.executables.isEmpty {
                                Text(record.executables.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(record.variables.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                                Text(verbatim: "\(key)=\(value)")
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer()
                        Button("gameConfig.environment.remove", role: .destructive) {
                            bottle.settings.gameConfigEnvironments.removeAll { $0.entryId == record.entryId }
                        }
                    }
                }
            }
        }
    }

    func revertGameConfig(_ snapshot: GameConfigSnapshot) {
        do {
            // revert deletes the snapshot file itself; deleting it again here
            // threw, so the reverted section never went away.
            let remainingVerbs = try GameConfigApplicator.revert(bottle: bottle, snapshot: snapshot)
            gameConfigSnapshot = nil
            if !remainingVerbs.isEmpty {
                logger.info(
                    "Config reverted; installed components remain: \(remainingVerbs.joined(separator: ", "))"
                )
            }
        } catch {
            logger.error("Failed to revert game config: \(error.localizedDescription)")
        }
    }
}

// MARK: - Diagnostics Helpers

extension ConfigView {
    /// Builds the bottle's stability report and shows it in a sheet.
    func showStabilityReport() {
        Task {
            stabilityDiagnosticReport = await StabilityDiagnostics.generateDiagnosticReport(for: bottle)
            showStabilityDiagnostics = true
        }
    }

    /// Opens the export sheet for the latest crash diagnosis. Calls
    /// `onUnavailable` instead when there is none to export: no program has a
    /// stored diagnosis, its log was never recorded, or the log has been pruned.
    func loadLatestDiagnosisAndExport(onUnavailable: @escaping () -> Void) {
        guard let program = bottle.mostRecentlyDiagnosedProgram,
              let logURL = program.settings.lastLogFileURL
        else {
            onUnavailable()
            return
        }
        Task {
            guard let diagnosis = await Wine.classifyLastRun(logFileURL: logURL, exitCode: 1) else {
                onUnavailable()
                return
            }
            exportPresentation = ExportPresentation(diagnosis: diagnosis, program: program)
        }
    }

    /// Shows the latest crash diagnosis. Calls `onUnavailable` instead when
    /// there is none to show: no program has a stored diagnosis (a launcher that
    /// exits cleanly never gets one), its log was never recorded, or the log has
    /// been pruned.
    func loadLatestDiagnosisAndView(onUnavailable: @escaping () -> Void) {
        guard let program = bottle.mostRecentlyDiagnosedProgram,
              let logURL = program.settings.lastLogFileURL
        else {
            onUnavailable()
            return
        }
        Task {
            guard let diagnosis = await Wine.classifyLastRun(logFileURL: logURL, exitCode: 1) else {
                onUnavailable()
                return
            }
            crashPresentation = BottleDiagnosisPresentation(
                diagnosis: diagnosis,
                program: program,
                logText: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "",
                logFileURL: logURL
            )
        }
    }
}

/// What the export sheet is exporting; `Identifiable` so `.sheet(item:)`
/// never presents without both a diagnosis and its program.
struct ExportPresentation: Identifiable {
    let id = UUID()
    let diagnosis: CrashDiagnosis
    let program: Program
}

/// What the bottle-level diagnostics sheet is showing.
struct BottleDiagnosisPresentation: Identifiable {
    let id = UUID()
    let diagnosis: CrashDiagnosis
    let program: Program
    let logText: String
    /// The log the diagnosis was made from, so a report quotes that run.
    let logFileURL: URL
}

// swiftlint:enable file_length
