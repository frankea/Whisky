// swiftlint:disable file_length
//
//  ProgramOverrideSettingsView.swift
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

import SwiftUI
import WhiskyKit

// swiftlint:disable type_body_length

/// Per-program override settings view with inherit/override toggle pattern.
///
/// Each overrideable group defaults to "Inherit from bottle" with a toggle
/// to switch to "Override", revealing controls with the current inherited value
/// as the starting value (copy-on-enable).
struct ProgramOverrideSettingsView: View {
    @ObservedObject var bottle: Bottle
    @ObservedObject var program: Program
    @Binding var isExpanded: Bool
    /// Opens the bottle's configuration page, where the advanced audio
    /// settings live. Without it the wizard does not offer to open them.
    var onOpenBottleConfig: (() -> Void)?

    @State private var showResetConfirmation = false
    @State private var diagnosisPresentation: DiagnosisPresentation?
    @State private var gameMatch: MatchResult?
    @State private var showGameConfigDetail: Bool = false
    @State private var recommendedDependencies: [DependencyDefinition] = []
    @State private var dependencyToInstall: DependencyDefinition?
    /// The audio troubleshooting wizard for this program's bottle, while it is open.
    @State private var audioWizard: AudioWizardPresentation?
    @State private var audioMonitor = AudioDeviceMonitor()
    /// Set when the wizard asked for the advanced audio settings; acted on
    /// once its sheet is gone so the navigation is not lost to the dismissal.
    @State private var openAdvancedAudioAfterWizard = false
    @AppStorage("audioAdvancedMode") private var audioAdvancedMode = false
    /// The bottle's virtual desktop as its registry has it, once read. The
    /// bottle's setting only mirrors the registry and misses changes made
    /// outside its Display section, such as in winecfg.
    @State private var bottleVirtualDesktopInRegistry: (enabled: Bool, resolution: String?)?
    /// Read from the runtime's version plist when the sync group appears, not
    /// on every redraw, and assumed until then.
    @State private var runtimeImplementsEnhancedSync = true
    /// Whether the program ships CEF and imports it, with no graphics import
    /// of its own: read off the main actor once when the page appears, rather
    /// than on every redraw.
    @State private var shipsCEF = false

    var body: some View {
        dependencyBadgeSection
        gameConfigSection
        Section("program.overrides.title", isExpanded: $isExpanded) {
            graphicsGroup
            syncGroup
            performanceGroup
            inputGroup
            displayGroup
            dllOverridesGroup
            winetricksSection
            resetButton
        }
        diagnosticsSection
        audioTroubleshootingSection
            .task {
                let url = program.url
                shipsCEF = await Task.detached(priority: .utility) {
                    ChromiumRuntimeDetector.suggestsCEF(for: url)
                }.value
                await loadGameMatch()
                await loadRecommendedDependencies()
            }
            .sheet(isPresented: $showGameConfigDetail) {
                if let match = gameMatch {
                    GameEntryDetailView(entry: match.entry, bottle: bottle, programURL: program.url)
                        .frame(minWidth: 600, minHeight: 500)
                }
            }
            // Item-based so the sheet is built from the value that presents it.
            // With isPresented plus a separate optional, the content closure can
            // evaluate before the diagnosis lands and presents an empty sheet.
            .sheet(item: $diagnosisPresentation) { presentation in
                DiagnosticsView(
                    diagnosis: presentation.diagnosis,
                    logText: presentation.logText,
                    programName: program.name,
                    bottleName: bottle.settings.name,
                    timestamp: Date(),
                    applyBottle: bottle,
                    applyProgramURL: program.url,
                    reportLogFileURL: presentation.logFileURL
                )
                .frame(minWidth: 600, minHeight: 400)
            }
            .sheet(item: $dependencyToInstall) { definition in
                DependencyInstallSheet(definition: definition, bottle: bottle)
                    .frame(minWidth: 500, minHeight: 400)
            }
    }

    // MARK: - Diagnostics Section

    private var diagnosticsSection: some View {
        Section("Diagnostics") {
            DiagnosisHistoryView(
                bottle: bottle,
                program: program,
                onViewDetails: { entry in
                    viewDiagnosisDetails(for: entry)
                },
                onReanalyze: { entry in
                    viewDiagnosisDetails(for: entry)
                },
                onAnalyzeLastRun: {
                    analyzeLastRun()
                }
            )

            if let lastDate = program.settings.lastDiagnosisDate {
                HStack {
                    Text("Last analyzed:")
                    Text(lastDate, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func viewDiagnosisDetails(for entry: DiagnosisHistoryEntry) {
        let logURL = Wine.logsFolder.appendingPathComponent(entry.logFileRef)
        Task {
            guard let diagnosis = await Wine.classifyLastRun(
                logFileURL: logURL,
                exitCode: 1
            )
            else { return }
            diagnosisPresentation = DiagnosisPresentation(
                diagnosis: diagnosis,
                logText: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "",
                logFileURL: logURL
            )
        }
    }

    private func analyzeLastRun() {
        guard let logURL = program.settings.lastLogFileURL else { return }
        Task {
            guard let diagnosis = await Wine.classifyLastRun(
                logFileURL: logURL,
                exitCode: 1
            )
            else { return }
            diagnosisPresentation = DiagnosisPresentation(
                diagnosis: diagnosis,
                logText: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "",
                logFileURL: logURL
            )
        }
    }

    // MARK: - Audio Troubleshooting Section

    private var audioTroubleshootingSection: some View {
        Section("config.title.audio") {
            Button("Troubleshoot Audio\u{2026}") {
                audioWizard = .make(for: bottle, monitor: audioMonitor)
            }
            .help("program.overrides.audio.troubleshoot.help")
        }
        .sheet(item: $audioWizard, onDismiss: openAdvancedAudioIfRequested) { presentation in
            AudioTroubleshootingWizardView(
                engine: presentation.engine,
                onDismiss: {
                    audioWizard = nil
                },
                onOpenAdvanced: onOpenBottleConfig == nil ? nil : {
                    openAdvancedAudioAfterWizard = true
                },
                onApplyFix: { actionId in
                    await AudioWizardPresentation.applyFix(actionId, bottle: bottle).failureReason
                }
            )
        }
    }

    /// Shows the bottle's audio settings in advanced mode on its configuration
    /// page, after the wizard asked for them.
    private func openAdvancedAudioIfRequested() {
        guard openAdvancedAudioAfterWizard else { return }
        openAdvancedAudioAfterWizard = false
        audioAdvancedMode = true
        onOpenBottleConfig?()
    }

    // MARK: - Dependency Badge

    @ViewBuilder
    private var dependencyBadgeSection: some View {
        if !recommendedDependencies.isEmpty {
            Section {
                ForEach(recommendedDependencies, id: \.id) { definition in
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(String(localized: "dependency.missing.banner \(definition.displayName)"))
                            .font(.callout)
                        Spacer()
                        Button(String(localized: "dependency.install")) {
                            dependencyToInstall = definition
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        Button(String(localized: "steam.stall.dismiss")) {
                            DependencyManager.dismissRecommendation(definition.id, for: program)
                            recommendedDependencies.removeAll { $0.id == definition.id }
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private nonisolated func loadRecommendedDependencies() async {
        let deps = await DependencyManager.recommendedDependencies(for: program, bottle: bottle)
        await MainActor.run {
            recommendedDependencies = deps
        }
    }

    // MARK: - Game Config Suggestion

    @ViewBuilder
    private var gameConfigSection: some View {
        if let match = gameMatch {
            Section(String(localized: "gameConfig.banner.recommended")) {
                GameConfigBannerView(
                    matchResult: match,
                    bottle: bottle,
                    programURL: program.url
                )

                Button {
                    showGameConfigDetail = true
                } label: {
                    HStack {
                        Text(match.entry.title)
                            .font(.subheadline)
                        Spacer()
                        Text(match.entry.rating.displayName)
                            .font(.caption)
                            .foregroundStyle(ratingColor(match.entry.rating))
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private nonisolated func loadGameMatch() async {
        let exeName = await program.url.lastPathComponent
        let exeURL = await program.url
        let steamAppId = SteamAppManifest.findAppIdForProgram(at: exeURL)

        let metadata = ProgramMetadata(
            exeName: exeName,
            exeURL: exeURL,
            steamAppId: steamAppId
        )

        let entries = GameDBLoader.loadDefaults()
        let match = GameMatcher.bestMatch(metadata: metadata, against: entries)

        await MainActor.run {
            gameMatch = match
        }
    }

    private func ratingColor(_ rating: CompatibilityRating) -> Color {
        switch rating {
        case .works: .green
        case .playable: .yellow
        case .unverified: .gray
        case .broken: .red
        case .notSupported: .red
        }
    }

    // MARK: - Graphics / DXVK Group

    private var graphicsGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.graphics",
                isOn: graphicsOverrideBinding
            )
            if hasGraphicsOverride {
                // Backend picker
                Picker("config.graphics.backend", selection: graphicsBackendBinding) {
                    // Payload-gated backends (DXMT on an old runtime) are not
                    // offered — except when this program already uses one, so
                    // the picker can still display the current selection.
                    let current = program.settings.overrides?.graphicsBackend
                    let offered = GraphicsBackend.allCases.filter { backend in
                        WhiskyWineInstaller.isBackendAvailable(backend) || backend == current
                    }
                    ForEach(offered, id: \.self) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }

                // Resolved, so a program on Recommended that runs DXVK does
                // not hide the controls that are in effect.
                if resolvedOverriddenBackend == .dxvk {
                    graphicsControls
                }

                // D3DMetal only takes the Metal 4 path for D3D12 devices, so
                // this is the one graphics setting a single title needs to be
                // able to turn off while the bottle keeps it.
                if resolvedOverriddenBackend == .d3dMetal {
                    Toggle("config.metal4", isOn: metal4Binding)
                }

                // Not gated on the backend: the Metal HUD is Apple's, and it
                // draws over DXVK titles too. The bottle value covers every
                // process in the prefix, launcher windows included, so this is
                // how one title gets the HUD to itself.
                Toggle("config.metalHud", isOn: metalHudBinding)

                // "Takes effect next launch" note
                Text("config.graphics.nextLaunch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                // Resolved, or a bottle on Recommended reports "Recommended".
                let backendName = resolvedBottleBackend.displayName
                let asyncState = onOff(bottle.settings.dxvkAsync)
                let hudState = hudDescription(bottle.settings.dxvkHud)
                inheritedSummary(
                    String(localized: "program.overrides.graphics.summary \(backendName) \(asyncState) \(hudState)")
                )
            }

            chromiumCaption
        }
    }

    /// What Recommended does for a program whose window Chromium draws, or a
    /// suggestion for an unlisted one that ships CEF (#372).
    @ViewBuilder
    private var chromiumCaption: some View {
        if let steering = dxvkSteering {
            switch effectiveBackendChoice {
            case .recommended:
                // Nothing to explain where the games already run on DXVK.
                if gamesBackend != .dxvk {
                    graphicsCaption(
                        GraphicsBackendResolver.resolution(for: steering).rationale(gamesBackend: gamesBackend)
                    )
                }
            case .dxvk where hasGraphicsOverride:
                HStack {
                    graphicsCaption(String(localized: "program.overrides.graphics.alreadyDXVK"))
                    Button("program.overrides.graphics.useRecommended") {
                        program.settings.overrides?.graphicsBackend = .recommended
                    }
                    .controlSize(.small)
                }
            case .dxvk:
                EmptyView()
            default:
                graphicsCaption(String(localized: "program.overrides.graphics.chromiumHint"))
            }
        } else if shipsCEF, effectiveResolvedBackend != .dxvk {
            HStack {
                graphicsCaption(String(localized: "program.overrides.graphics.cefSuggestion"))
                Button("program.overrides.graphics.useDXVK") {
                    if !hasGraphicsOverride {
                        graphicsOverrideBinding.wrappedValue = true
                    }
                    program.settings.overrides?.graphicsBackend = .dxvk
                }
                .controlSize(.small)
            }
        }
    }

    private func graphicsCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var graphicsControls: some View {
        Toggle("config.dxvk.async", isOn: dxvkAsyncBinding)
        Picker("config.dxvkHud", selection: dxvkHudBinding) {
            Text("config.dxvkHud.full").tag(DXVKHUD.full)
            Text("config.dxvkHud.partial").tag(DXVKHUD.partial)
            Text("config.dxvkHud.fps").tag(DXVKHUD.fps)
            Text("config.dxvkHud.off").tag(DXVKHUD.off)
        }
    }

    // MARK: - Sync Group

    private var syncGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.sync",
                isOn: syncOverrideBinding
            )
            if hasSyncOverride {
                Picker("config.enhancedSync", selection: enhancedSyncBinding) {
                    Text("config.enhancedSync.none").tag(EnhancedSync.none)
                    Text("config.enhancedSync.esync").tag(EnhancedSync.esync)
                    Text("config.enhancedSync.msync").tag(EnhancedSync.msync)
                }
                if !runtimeImplementsEnhancedSync {
                    Text("config.enhancedSync.runtimeUnsupported")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                inheritedSummary(syncDescription(bottle.settings.enhancedSync))
            }
        }
        .task {
            runtimeImplementsEnhancedSync = WhiskyWineInstaller.runtimeImplementsEnhancedSync()
        }
    }

    // MARK: - Performance Group

    private var performanceGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.performance",
                isOn: performanceOverrideBinding
            )
            if hasPerformanceOverride {
                performanceControls
            } else {
                inheritedSummary(
                    String(
                        localized: "program.overrides.performance.summary \(onOff(bottle.settings.shaderCacheEnabled))"
                    )
                )
            }
        }
    }

    private var performanceControls: some View {
        Toggle("config.shaderCache", isOn: shaderCacheBinding)
    }

    // MARK: - Input Group

    private var inputGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.input",
                isOn: inputOverrideBinding
            )
            if hasInputOverride {
                inputControls
            } else {
                let compatState = onOff(bottle.settings.controllerCompatibilityMode)
                let labelsState = onOff(bottle.settings.useButtonLabels)
                inheritedSummary(
                    String(localized: "program.overrides.input.summary \(compatState) \(labelsState)")
                )
            }
        }
    }

    @ViewBuilder
    private var inputControls: some View {
        Toggle("config.controllerCompat", isOn: controllerCompatBinding)
        Toggle("config.disableHIDAPI", isOn: disableHIDAPIBinding)
        Toggle("config.allowBackgroundEvents", isOn: allowBackgroundBinding)
        Toggle("config.disableControllerMapping", isOn: disableControllerMappingBinding)
        Toggle("config.useButtonLabels", isOn: useButtonLabelsBinding)
    }

    // MARK: - Display Group

    private var displayGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.display",
                isOn: displayOverrideBinding
            )
            if hasDisplayOverride {
                displayControls
            } else {
                if bottleVirtualDesktopEnabled {
                    inheritedSummary(
                        String(localized: "program.overrides.display.enabledSummary \(bottleVirtualDesktopSize)")
                    )
                } else {
                    inheritedSummary(String(localized: "config.virtualDesktop.off"))
                }
            }
        }
        .task(id: bottle.url) {
            bottleVirtualDesktopInRegistry = try? await Wine.virtualDesktop(bottle: bottle)
        }
    }

    /// Whether the bottle runs its programs in a virtual desktop: the registry's
    /// answer once read, the bottle's setting until then.
    private var bottleVirtualDesktopEnabled: Bool {
        bottleVirtualDesktopInRegistry?.enabled ?? bottle.settings.virtualDesktopEnabled
    }

    /// The size of the bottle's virtual desktop, from its settings, or from the
    /// registry when the settings do not know it is on.
    private var bottleVirtualDesktopSize: String {
        if !bottle.settings.virtualDesktopEnabled, let resolution = bottleVirtualDesktopInRegistry?.resolution {
            return resolution
        }
        let preset = bottle.settings.resolutionPreset
        return preset.dimensions.map { "\($0.width)x\($0.height)" }
            ?? (preset == .custom
                ? "\(bottle.settings.customResolutionWidth)x\(bottle.settings.customResolutionHeight)"
                : String(localized: "config.virtualDesktop.matchDisplay.label"))
    }

    @ViewBuilder
    private var displayControls: some View {
        Toggle("config.virtualDesktop", isOn: virtualDesktopEnabledBinding)
        if program.settings.overrides?.virtualDesktopEnabled == true {
            Picker("config.virtualDesktop.resolution", selection: displayPresetBinding) {
                ForEach(ResolutionPreset.allCases, id: \.self) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            if program.settings.overrides?.resolutionPreset == .custom {
                HStack {
                    TextField(
                        "1920",
                        value: displayCustomWidthBinding,
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    Text("\u{00D7}")
                        .foregroundStyle(.secondary)
                    TextField(
                        "1080",
                        value: displayCustomHeightBinding,
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                }
            }
        }
        Text("programOverride.display.info")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: - DLL Overrides Group

    private var dllOverridesGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "program.overrides.dll",
                isOn: dllOverrideBinding
            )
            if hasDLLOverride {
                DLLOverrideEditor(
                    managedOverrides: computedManagedOverrides,
                    customOverrides: programDLLOverridesBinding,
                    warnings: computedDLLWarnings
                )
            } else {
                inheritedSummary(
                    String(
                        format: String(localized: "program.overrides.dll.customCount"),
                        bottle.settings.dllOverrides.count
                    )
                )
            }
        }
    }

    // MARK: - Winetricks Verbs Section (Read-Only)

    private var winetricksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("program.overrides.winetricks.title")
                .font(.headline)
            Text("program.overrides.winetricks.subtitle")
                .font(.caption)
                .foregroundStyle(.secondary)

            let verbs = installedVerbs
            if verbs.isEmpty {
                Text("program.overrides.winetricks.none")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(verbs, id: \.self) { verb in
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(verb)
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Toggle(
                            "program.overrides.winetricks.usedByProgram",
                            isOn: verbTagBinding(for: verb)
                        )
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        Text("program.overrides.winetricks.usedByProgram")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Reset Button

    private var resetButton: some View {
        Button(role: .destructive) {
            showResetConfirmation = true
        } label: {
            Text("program.overrides.reset")
        }
        .alert(
            "program.overrides.reset",
            isPresented: $showResetConfirmation
        ) {
            Button("program.overrides.reset", role: .destructive) {
                program.settings.overrides = nil
            }
            Button("button.cancel", role: .cancel) {}
        } message: {
            Text("program.overrides.reset.confirm")
        }
    }

    // MARK: - Helper Views

    private func inheritedSummary(_ text: String) -> some View {
        HStack {
            Text("program.overrides.inherited")
                .foregroundStyle(.secondary)
                .font(.caption)
            Text(text)
                .foregroundStyle(.secondary)
                .font(.caption)
        }
    }

    // MARK: - Computed Properties

    private var hasGraphicsOverride: Bool {
        program.settings.overrides?.graphicsBackend != nil
    }

    /// Why Recommended runs this program on DXVK, if it does: a launcher, a
    /// Chromium front end from the table, or an Electron or NW.js app. Read
    /// from the program's scan, never from its files.
    private var dxvkSteering: DXVKSteering? {
        program.dxvkSteering
    }

    /// The backend this program's launches choose, before Recommended resolves.
    private var effectiveBackendChoice: GraphicsBackend {
        program.settings.overrides?.graphicsBackend ?? bottle.settings.graphicsBackend
    }

    /// What the bottle's games run on, which the programs a steered one starts keep.
    private var gamesBackend: GraphicsBackend {
        bottle.settings.graphicsBackend == .recommended
            ? GraphicsBackendResolver.resolve()
            : bottle.settings.graphicsBackend
    }

    /// The backend this program actually launches with, with or without an override.
    private var effectiveResolvedBackend: GraphicsBackend {
        hasGraphicsOverride ? resolvedOverriddenBackend : resolvedBottleBackend
    }

    /// The backend this program actually launches with. Recommended resolves
    /// for the program, so a launcher or front end reports DXVK.
    private var resolvedOverriddenBackend: GraphicsBackend {
        let backend = program.settings.overrides?.graphicsBackend ?? .recommended
        return backend == .recommended ? GraphicsBackendResolver.resolution(for: dxvkSteering).backend : backend
    }

    /// The bottle's backend, resolved for this program, for the inherited summary.
    private var resolvedBottleBackend: GraphicsBackend {
        bottle.settings.graphicsBackend == .recommended
            ? GraphicsBackendResolver.resolution(for: dxvkSteering).backend
            : bottle.settings.graphicsBackend
    }

    private var hasSyncOverride: Bool {
        program.settings.overrides?.enhancedSync != nil
    }

    private var hasPerformanceOverride: Bool {
        program.settings.overrides?.shaderCacheEnabled != nil
    }

    private var hasInputOverride: Bool {
        program.settings.overrides?.controllerCompatibilityMode != nil
    }

    private var hasDisplayOverride: Bool {
        program.settings.overrides?.virtualDesktopEnabled != nil
    }

    private var hasDLLOverride: Bool {
        program.settings.overrides?.dllOverrides != nil
    }

    private var installedVerbs: [String] {
        let cache = WinetricksVerbCache.load(from: bottle.url)
        return (cache?.installedVerbs ?? []).sorted()
    }

    private var computedManagedOverrides: [(entry: DLLOverrideEntry, source: String)] {
        var managed: [(entry: DLLOverrideEntry, source: String)] = []
        if bottle.settings.graphicsBackend == .dxvk {
            for entry in DLLOverrideResolver.dxvkPreset(builtinD3D12IsD3DMetal: GPTKImporter.isDeployed()) {
                managed.append((
                    entry: entry,
                    source: String(localized: "config.dllOverrides.source.dxvk")
                ))
            }
        }
        return managed
    }

    private var computedDLLWarnings: [DLLOverrideWarning] {
        let managedEntries: [(entry: DLLOverrideEntry, source: DLLOverrideSource)] = computedManagedOverrides.map {
            ($0.entry, .dxvk)
        }
        let programDLLs = program.settings.overrides?.dllOverrides ?? []
        let resolver = DLLOverrideResolver(
            managed: managedEntries,
            bottleCustom: bottle.settings.dllOverrides,
            programCustom: programDLLs
        )
        return resolver.resolve().warnings
    }

    // MARK: - Override Group Toggle Bindings

    private var graphicsOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasGraphicsOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.graphicsBackend = bottle.settings.graphicsBackend
                    // `dxvk` is not seeded: the launch path ignores it whenever
                    // a backend override is set, and one is set right here.
                    program.settings.overrides?.dxvkAsync = bottle.settings.dxvkAsync
                    program.settings.overrides?.dxvkHud = bottle.settings.dxvkHud
                    program.settings.overrides?.metal4Enabled = bottle.settings.metal4Enabled
                    program.settings.overrides?.metalHud = bottle.settings.metalHud
                } else {
                    program.settings.overrides?.graphicsBackend = nil
                    program.settings.overrides?.dxvk = nil
                    program.settings.overrides?.dxvkAsync = nil
                    program.settings.overrides?.dxvkHud = nil
                    program.settings.overrides?.metal4Enabled = nil
                    program.settings.overrides?.metalHud = nil
                }
            }
        )
    }

    private var syncOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasSyncOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.enhancedSync = bottle.settings.enhancedSync
                } else {
                    program.settings.overrides?.enhancedSync = nil
                }
            }
        )
    }

    private var performanceOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasPerformanceOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.shaderCacheEnabled = bottle.settings.shaderCacheEnabled
                } else {
                    program.settings.overrides?.shaderCacheEnabled = nil
                }
            }
        )
    }

    private var inputOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasInputOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.controllerCompatibilityMode =
                        bottle.settings.controllerCompatibilityMode
                    program.settings.overrides?.disableHIDAPI = bottle.settings.disableHIDAPI
                    program.settings.overrides?.allowBackgroundEvents = bottle.settings.allowBackgroundEvents
                    program.settings.overrides?.disableControllerMapping = bottle.settings.disableControllerMapping
                    program.settings.overrides?.useButtonLabels = bottle.settings.useButtonLabels
                } else {
                    program.settings.overrides?.controllerCompatibilityMode = nil
                    program.settings.overrides?.disableHIDAPI = nil
                    program.settings.overrides?.allowBackgroundEvents = nil
                    program.settings.overrides?.disableControllerMapping = nil
                    program.settings.overrides?.useButtonLabels = nil
                }
            }
        )
    }

    private var displayOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasDisplayOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.virtualDesktopEnabled = bottleVirtualDesktopEnabled
                    program.settings.overrides?.resolutionPreset = bottle.settings.resolutionPreset
                    program.settings.overrides?.customResolutionWidth = bottle.settings.customResolutionWidth
                    program.settings.overrides?.customResolutionHeight = bottle.settings.customResolutionHeight
                } else {
                    program.settings.overrides?.virtualDesktopEnabled = nil
                    program.settings.overrides?.resolutionPreset = nil
                    program.settings.overrides?.customResolutionWidth = nil
                    program.settings.overrides?.customResolutionHeight = nil
                }
            }
        )
    }

    private var dllOverrideBinding: Binding<Bool> {
        Binding(
            get: { hasDLLOverride },
            set: { isOn in
                ensureOverrides()
                if isOn {
                    program.settings.overrides?.dllOverrides = bottle.settings.dllOverrides
                } else {
                    program.settings.overrides?.dllOverrides = nil
                }
            }
        )
    }

    // MARK: - Individual Setting Bindings

    private var graphicsBackendBinding: Binding<GraphicsBackend> {
        Binding(
            get: { program.settings.overrides?.graphicsBackend ?? bottle.settings.graphicsBackend },
            set: { program.settings.overrides?.graphicsBackend = $0 }
        )
    }

    private var dxvkAsyncBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.dxvkAsync ?? bottle.settings.dxvkAsync },
            set: { program.settings.overrides?.dxvkAsync = $0 }
        )
    }

    private var metal4Binding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.metal4Enabled ?? bottle.settings.metal4Enabled },
            set: { program.settings.overrides?.metal4Enabled = $0 }
        )
    }

    private var metalHudBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.metalHud ?? bottle.settings.metalHud },
            set: { program.settings.overrides?.metalHud = $0 }
        )
    }

    private var dxvkHudBinding: Binding<DXVKHUD> {
        Binding(
            get: { program.settings.overrides?.dxvkHud ?? bottle.settings.dxvkHud },
            set: { program.settings.overrides?.dxvkHud = $0 }
        )
    }

    private var enhancedSyncBinding: Binding<EnhancedSync> {
        Binding(
            get: { program.settings.overrides?.enhancedSync ?? bottle.settings.enhancedSync },
            set: { program.settings.overrides?.enhancedSync = $0 }
        )
    }

    private var shaderCacheBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.shaderCacheEnabled ?? bottle.settings.shaderCacheEnabled },
            set: { program.settings.overrides?.shaderCacheEnabled = $0 }
        )
    }

    private var controllerCompatBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.controllerCompatibilityMode ?? false },
            set: { program.settings.overrides?.controllerCompatibilityMode = $0 }
        )
    }

    private var disableHIDAPIBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.disableHIDAPI ?? false },
            set: { program.settings.overrides?.disableHIDAPI = $0 }
        )
    }

    private var allowBackgroundBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.allowBackgroundEvents ?? false },
            set: { program.settings.overrides?.allowBackgroundEvents = $0 }
        )
    }

    private var disableControllerMappingBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.disableControllerMapping ?? false },
            set: { program.settings.overrides?.disableControllerMapping = $0 }
        )
    }

    private var useButtonLabelsBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.useButtonLabels ?? false },
            set: { program.settings.overrides?.useButtonLabels = $0 }
        )
    }

    private var virtualDesktopEnabledBinding: Binding<Bool> {
        Binding(
            get: { program.settings.overrides?.virtualDesktopEnabled ?? false },
            set: { program.settings.overrides?.virtualDesktopEnabled = $0 }
        )
    }

    private var displayPresetBinding: Binding<ResolutionPreset> {
        Binding(
            get: { program.settings.overrides?.resolutionPreset ?? .r1920x1080 },
            set: { program.settings.overrides?.resolutionPreset = $0 }
        )
    }

    private var displayCustomWidthBinding: Binding<Int> {
        Binding(
            get: { program.settings.overrides?.customResolutionWidth ?? 1_920 },
            set: { program.settings.overrides?.customResolutionWidth = min(max($0, 640), 7_680) }
        )
    }

    private var displayCustomHeightBinding: Binding<Int> {
        Binding(
            get: { program.settings.overrides?.customResolutionHeight ?? 1_080 },
            set: { program.settings.overrides?.customResolutionHeight = min(max($0, 480), 4_320) }
        )
    }

    private var programDLLOverridesBinding: Binding<[DLLOverrideEntry]> {
        Binding(
            get: { program.settings.overrides?.dllOverrides ?? [] },
            set: { program.settings.overrides?.dllOverrides = $0 }
        )
    }

    private func verbTagBinding(for verb: String) -> Binding<Bool> {
        Binding(
            get: {
                program.settings.overrides?.taggedVerbs?.contains(verb) ?? false
            },
            set: { isTagged in
                ensureOverrides()
                if program.settings.overrides?.taggedVerbs == nil {
                    program.settings.overrides?.taggedVerbs = []
                }
                if isTagged {
                    if !(program.settings.overrides?.taggedVerbs?.contains(verb) ?? false) {
                        program.settings.overrides?.taggedVerbs?.append(verb)
                    }
                } else {
                    program.settings.overrides?.taggedVerbs?.removeAll { $0 == verb }
                }
            }
        )
    }

    // MARK: - Helpers

    private func ensureOverrides() {
        if program.settings.overrides == nil {
            program.settings.overrides = ProgramOverrides()
        }
    }

    private func hudDescription(_ hud: DXVKHUD) -> String {
        switch hud {
        case .full: String(localized: "config.dxvkHud.full")
        case .partial: String(localized: "config.dxvkHud.partial")
        case .fps: String(localized: "config.dxvkHud.fps")
        case .off: String(localized: "config.dxvkHud.off")
        }
    }

    private func syncDescription(_ sync: EnhancedSync) -> String {
        switch sync {
        case .none: String(localized: "config.enhancedSync.none")
        case .esync: String(localized: "config.enhancedSync.esync")
        case .msync: String(localized: "config.enhancedSync.msync")
        }
    }

    /// "On" or "Off" for a bottle setting shown in an inherited summary.
    private func onOff(_ value: Bool) -> String {
        value
            ? String(localized: "config.retinaMode.on")
            : String(localized: "config.retinaMode.off")
    }
}

// swiftlint:enable type_body_length

/// What a diagnostics sheet is showing; `Identifiable` so it can drive
/// `.sheet(item:)` and the sheet is never presented without a diagnosis.
struct DiagnosisPresentation: Identifiable {
    let id = UUID()
    let diagnosis: CrashDiagnosis
    let logText: String
    /// The log the diagnosis was made from, so a report quotes that run.
    let logFileURL: URL
}
