// swiftlint:disable file_length
//
//  WhiskyApp.swift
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

import os.log
import Sparkle
import SwiftUI
import WhiskyKit

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.franke.Whisky", category: "WhiskyApp")

@main
// swiftlint:disable:next type_body_length
struct WhiskyApp: App {
    /// True when launched by the UI test harness (the `-WhiskyUITestMode` launch
    /// argument set in `WhiskyUITests`). UI tests run without a Wine runtime
    /// installed, which would otherwise auto-present the first-launch setup sheet
    /// over the main window and race every toolbar interaction; this lets that
    /// auto-presentation (and the update check) be skipped in tests.
    static let isUITesting = ProcessInfo.processInfo.arguments.contains("-WhiskyUITestMode")

    /// Scene id for the main window, used to reopen it from the menu-bar extra.
    static let mainWindowID = "main"

    /// Opt-in: show a menu-bar extra and keep Whisky running after the main
    /// window closes (see `AppDelegate.applicationShouldTerminateAfterLastWindowClosed`).
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = false
    /// Set once the original-Whisky import has been offered automatically, so
    /// it is never offered again (it stays available from the File menu).
    @AppStorage("hasOfferedLegacyMigration") private var hasOfferedLegacyMigration = false
    @State var showSetup: Bool = false
    @State private var showMigrate: Bool = false
    @State private var showDiagnosticsSheet: Bool = false
    @State private var showTroubleshootingPicker: Bool = false
    /// The wizard sheet's target. Item-based: a flag-presented sheet whose
    /// content read separate optionals opened empty from the Help menu.
    @State private var troubleshootingTarget: TroubleshootingTarget?
    /// What the Help menu picker chose, presented once the picker is gone:
    /// a sheet can't open while the one before it is still closing.
    @State private var pendingTroubleshootingTarget: TroubleshootingTarget?
    @State private var crashDiagnosisBanner: CrashDiagnosisBannerState?
    @State private var crashDiagnosisSheet: CrashDiagnosisBannerState?
    @State private var crashDiagnosisLogText: String = ""
    @State private var reportProblem: ReportProblemContext?
    @State private var audioDeviceToast: ToastData?
    @State private var audioMonitor = AudioDeviceMonitor()
    @State private var audioAlertTracker = AudioAlertTracker()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openURL) var openURL
    private let updaterController: SPUStandardUpdaterController

    init() {
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: SparkleUpdaterDelegate.shared
        )
        Telemetry.startIfConsented()
    }

    /// Brings a deployed GPTK payload up to date at launch, in one background
    /// task so the steps never run over each other.
    ///
    /// - The stored payload is checked first if nothing has checked it as it
    ///   is now (a store imported before imports verified Apple's signature),
    ///   and a deployment of a store that fails is taken back out.
    /// - A stored payload goes into a GPTK-capable engine that has no D3DMetal
    ///   yet. Those engines are installed by hand with Whisky quit, so this is
    ///   the first chance to deploy into one (#358). Bottles Steam's profile
    ///   had to switch to DXVK can then go back to Recommended.
    /// - The MetalFX and NVAPI bridges and the D3D12 video processor go into
    ///   runtimes that already hold the payload. Deploying does this too, but
    ///   an install set up before they existed never deploys again, so without
    ///   this they would stay missing until it happened to reimport. Each step
    ///   is idempotent and a no-op on runtimes it does not apply to.
    private func updateGPTKPayloadIfNeeded() {
        var data = BottleData()
        let bottles = data.loadBottles().map(\.url)
        Task.detached(priority: .background) {
            GPTKImporter.verifyStoredPayload()
            if GPTKImporter.deployStoredPayloadIfMissing() {
                await MainActor.run {
                    BottleVM.shared.migrateLauncherBackends()
                }
            }
            GPTKImporter.ensureMetalFXBridgeInstalled()
            GPTKImporter.ensureNVAPIBridgeInstalled()
            GPTKImporter.ensureVideoProcessorInstalled(bottles: bottles)
        }
    }

    /// Offers the original-Whisky import once, when the archived app left
    /// bottles this fork hasn't registered yet. Most people installing the fork
    /// are coming from the original app, and the import is otherwise only
    /// reachable from the File menu, so a first launch would create a fresh
    /// bottle without ever mentioning the old ones.
    ///
    /// Called when the main window appears and when setup closes, so the sheet
    /// never competes with the first-launch setup sheet for presentation.
    private func offerLegacyMigrationIfNeeded() {
        guard !Self.isUITesting, !hasOfferedLegacyMigration, !showSetup, !showMigrate,
              LegacyBottleImport.legacyContainerExists()
        else { return }
        let importable = LegacyBottleImport.importableBottleURLs(
            existingPaths: BottleVM.shared.bottlesList.paths
        )
        guard !importable.isEmpty else { return }
        hasOfferedLegacyMigration = true
        showMigrate = true
    }

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            ContentView(showSetup: $showSetup)
                // Wide enough for two columns of library cards next to the
                // sidebar. At 600 the grid could only ever draw one.
                .frame(minWidth: ViewWidth.window, minHeight: 316)
                .environmentObject(BottleVM.shared)
                .onAppear {
                    NSWindow.allowsAutomaticWindowTabbing = false
                    Task.detached {
                        await WhiskyApp.deleteOldLogs()
                    }
                    updateGPTKPayloadIfNeeded()
                    startAudioDeviceListening()
                    // Without a runtime, ContentView is about to present setup;
                    // the onChange below offers the import once that closes.
                    if WhiskyWineInstaller.isWhiskyWineInstalled() {
                        offerLegacyMigrationIfNeeded()
                    }
                }
                .onChange(of: showSetup) { _, isShowing in
                    if !isShowing {
                        offerLegacyMigrationIfNeeded()
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: .crashDiagnosisAvailable)
                ) { notification in
                    handleCrashDiagnosisNotification(notification)
                }
                .sheet(isPresented: $showDiagnosticsSheet) {
                    DiagnosticsPickerSheet()
                        .environmentObject(BottleVM.shared)
                }
                .sheet(isPresented: $showTroubleshootingPicker, onDismiss: {
                    troubleshootingTarget = pendingTroubleshootingTarget
                    pendingTroubleshootingTarget = nil
                }, content: {
                    TroubleshootingTargetPicker(
                        bottles: BottleVM.shared.bottles
                    ) { bottle, program in
                        pendingTroubleshootingTarget = TroubleshootingTarget(
                            bottle: bottle,
                            program: program,
                            entryContext: .helpMenu(bottleURL: bottle.url, programURL: program?.url)
                        )
                    }
                })
                .sheet(item: $troubleshootingTarget) { target in
                    TroubleshootingWizardView(
                        bottle: target.bottle,
                        program: target.program,
                        entryContext: target.entryContext
                    )
                }
                .sheet(item: $reportProblem) { context in
                    ReportProblemSheet(initial: context)
                }
                .sheet(isPresented: $showMigrate) {
                    MigrateBottlesSheet()
                        .environmentObject(BottleVM.shared)
                }
                .sheet(item: $crashDiagnosisSheet) { banner in
                    DiagnosticsView(
                        diagnosis: banner.diagnosis,
                        logText: crashDiagnosisLogText,
                        programName: banner.programName,
                        bottleName: bottle(forProgramPath: banner.programPath)?.settings.name ?? "",
                        timestamp: Date(),
                        applyBottle: bottle(forProgramPath: banner.programPath),
                        applyProgramURL: URL(fileURLWithPath: banner.programPath),
                        reportLogFileURL: banner.logFileURL
                    )
                    .frame(minWidth: 600, minHeight: 400)
                }
                .overlay(alignment: .top) {
                    if let banner = crashDiagnosisBanner {
                        crashDiagnosisBannerView(banner)
                    }
                }
                .toast($audioDeviceToast)
        }
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                SparkleView(updater: updaterController.updater)
            }
            CommandGroup(before: .systemServices) {
                Divider()
                Button("open.setup") {
                    showSetup = true
                }
                Button("install.cli") {
                    Task {
                        await WhiskyCmd.install()
                    }
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("open.bottle") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = false
                    panel.begin { result in
                        if result == .OK {
                            if let url = panel.urls.first {
                                // Task inherits main actor context from SwiftUI commands builder
                                Task {
                                    BottleVM.shared.bottlesList.paths.append(url)
                                    BottleVM.shared.loadBottles()
                                }
                            }
                        }
                    }
                }
                .keyboardShortcut("I", modifiers: [.command])
                Button("Migrate from the Original Whisky…") {
                    showMigrate = true
                }
            }
            CommandGroup(after: .importExport) {
                Button("open.logs") {
                    WhiskyApp.openLogsFolder()
                }
                .keyboardShortcut("L", modifiers: [.command])
                Button("kill.bottles") {
                    WhiskyApp.killBottles()
                }
                .keyboardShortcut("K", modifiers: [.command, .shift])
                Button("wine.clearShaderCaches") {
                    WhiskyApp.killBottles() // Better not make things more complicated for ourselves
                    WhiskyApp.wipeShaderCaches()
                }
            }
            CommandGroup(replacing: .help) {
                Button("help.github") {
                    if let url = URL(string: "https://github.com/frankea/Whisky") {
                        openURL(url)
                    }
                }
                Button("help.issues") {
                    if let url = URL(string: "https://github.com/frankea/Whisky/issues") {
                        openURL(url)
                    }
                }
                Divider()
                Button("Run Diagnostics\u{2026}") {
                    showDiagnosticsSheet = true
                }
                .keyboardShortcut("D", modifiers: [.command, .shift])
                Button(String(localized: "troubleshooting.entry.helpMenu")) {
                    showTroubleshootingPicker = true
                }
                .keyboardShortcut("T", modifiers: [.command, .shift])
                Divider()
                Button("report.menu") {
                    reportProblem = ReportProblemContext()
                }
                .keyboardShortcut("R", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView()
        }
        MenuBarExtra("Whisky", systemImage: "wineglass", isInserted: $showMenuBarExtra) {
            WhiskyMenuBarView()
                .environmentObject(BottleVM.shared)
        }
    }

    // MARK: - Crash Diagnosis Notification

    private func handleCrashDiagnosisNotification(_ notification: Notification) {
        guard let diagnosis = notification.userInfo?["diagnosis"] as? CrashDiagnosis,
              let programPath = notification.userInfo?["programPath"] as? String,
              let logFileURL = notification.userInfo?["logFileURL"] as? URL
        else { return }

        let programName = URL(fileURLWithPath: programPath).deletingPathExtension().lastPathComponent
        crashDiagnosisBanner = CrashDiagnosisBannerState(
            diagnosis: diagnosis,
            programName: programName,
            programPath: programPath,
            logFileURL: logFileURL
        )

        // Auto-dismiss after 8 seconds
        Task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation {
                crashDiagnosisBanner = nil
            }
        }
    }

    private func crashDiagnosisBannerView(_ banner: CrashDiagnosisBannerState) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("Crash detected \u{2014} \(banner.programName)")
                .fontWeight(.medium)
            Spacer()
            Button("View Diagnosis") {
                openDiagnosisFromCrash(banner)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button(String(localized: "troubleshooting.entry.troubleshoot")) {
                openTroubleshootingFromCrash(banner)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Button {
                withAnimation {
                    crashDiagnosisBanner = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(.controlBackgroundColor))
                .shadow(radius: 4)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Troubleshooting from Crash Banner

    /// The bottle whose prefix contains `programPath`, if any.
    private func bottle(forProgramPath programPath: String) -> Bottle? {
        BottleVM.shared.bottles.first { bottle in
            programPath.hasPrefix(bottle.url.path(percentEncoded: false))
        }
    }

    private func openDiagnosisFromCrash(_ banner: CrashDiagnosisBannerState) {
        withAnimation {
            crashDiagnosisBanner = nil
        }
        Task {
            crashDiagnosisLogText = (try? String(contentsOf: banner.logFileURL, encoding: .utf8)) ?? ""
            crashDiagnosisSheet = banner
        }
    }

    private func openTroubleshootingFromCrash(_ banner: CrashDiagnosisBannerState) {
        withAnimation {
            crashDiagnosisBanner = nil
        }

        guard let bottle = bottle(forProgramPath: banner.programPath) else {
            // Fallback: open picker if we could not match the program
            showTroubleshootingPicker = true
            return
        }

        let program = bottle.programs.first { program in
            program.url.path(percentEncoded: false) == banner.programPath
        }
        let evidence: [String: String] = [
            "crashCategory": banner.diagnosis.primaryCategory?.rawValue ?? "unknown",
            "logFileURL": banner.logFileURL.absoluteString
        ]
        troubleshootingTarget = TroubleshootingTarget(
            bottle: bottle,
            program: program,
            entryContext: .launchFailure(
                programURL: program?.url ?? URL(fileURLWithPath: banner.programPath),
                bottleURL: bottle.url,
                evidence: evidence
            )
        )
    }

    // MARK: - Audio Device Alerts

    private func startAudioDeviceListening() {
        audioMonitor.startListening { event in
            Task { @MainActor in
                guard audioAlertTracker.shouldAlert(deviceName: event.deviceName) else { return }

                switch event.eventType {
                case .defaultOutputChanged, .disconnected:
                    let message = deviceAlertMessage(
                        String(localized: "audio.alert.disconnected"),
                        deviceName: event.deviceName
                    )
                    audioDeviceToast = ToastData(message: message, style: .info)
                case .reconnected:
                    let message = deviceAlertMessage(
                        String(localized: "audio.alert.reconnected"),
                        deviceName: event.deviceName
                    )
                    audioDeviceToast = ToastData(message: message, style: .success)
                case .sampleRateChanged:
                    // Check for low sample rate (HFP/Bluetooth issue)
                    if let device = audioMonitor.defaultOutputDevice(),
                       device.sampleRate < 22_050, device.sampleRate > 0 {
                        let message = deviceAlertMessage(
                            String(localized: "audio.alert.lowSampleRate"),
                            deviceName: event.deviceName
                        )
                        audioDeviceToast = ToastData(message: message, style: .info)
                    }
                }
            }
        }
    }

    /// An audio alert followed by the device's name, joined with the
    /// translated "%@: %@" pattern so each language punctuates it its own way.
    private func deviceAlertMessage(_ alertText: String, deviceName: String) -> String {
        String(localized: "\(alertText): \(deviceName)")
    }
}

// MARK: - WhiskyApp Utility Methods

extension WhiskyApp {
    @MainActor
    static func killBottles() {
        for bottle in BottleVM.shared.bottles {
            // killBottle is fire-and-forget; errors are logged internally
            Wine.killBottle(bottle: bottle)
        }
    }

    static func openLogsFolder() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: Wine.logsFolder.path)
    }

    static func deleteOldLogs() {
        let pastDate = Date().addingTimeInterval(-7 * 24 * 60 * 60)

        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Wine.logsFolder,
            includingPropertiesForKeys: [.creationDateKey]
        )
        else {
            return
        }

        let logs = urls.filter { url in
            url.pathExtension == "log"
        }

        let oldLogs = logs.filter { url in
            do {
                let resourceValues = try url.resourceValues(forKeys: [.creationDateKey])

                return resourceValues.creationDate ?? Date() < pastDate
            } catch {
                return false
            }
        }

        for log in oldLogs {
            do {
                try FileManager.default.removeItem(at: log)
            } catch {
                logger.warning("Failed to delete log: \(error.localizedDescription)")
            }
        }
    }

    static func wipeShaderCaches() {
        let getconf = Process()
        getconf.executableURL = URL(fileURLWithPath: "/usr/bin/getconf")
        getconf.arguments = ["DARWIN_USER_CACHE_DIR"]
        let pipe = Pipe()
        getconf.standardOutput = pipe
        do {
            try getconf.run()
        } catch {
            logger.error("Failed to run getconf: \(error.localizedDescription)")
            return
        }
        getconf.waitUntilExit()

        let getconfOutput: Data
        do {
            getconfOutput = try pipe.fileHandleForReading.readToEnd() ?? Data()
        } catch {
            logger.error("Failed to read getconf output: \(error.localizedDescription)")
            return
        }

        guard let getconfOutputString = String(data: getconfOutput, encoding: .utf8) else {
            logger.error("Failed to decode getconf output as UTF-8")
            return
        }
        let d3dmPath = URL(fileURLWithPath: getconfOutputString.trimmingCharacters(in: .whitespacesAndNewlines))
            .appending(path: "d3dm").path
        do {
            try FileManager.default.removeItem(atPath: d3dmPath)
            logger.info("Successfully cleared shader caches")
        } catch {
            logger.warning("Failed to remove shader cache at \(d3dmPath): \(error.localizedDescription)")
        }
    }
}
