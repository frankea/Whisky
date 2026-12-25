//
//  BottleView.swift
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
import UniformTypeIdentifiers
import WhiskyKit

enum BottleStage {
    case config
    case programs
    case processes
    case gameConfigs
}

struct BottleView: View {
    @ObservedObject var bottle: Bottle
    @State private var previewCache: CnCMapPreviews.Cache?
    @State private var path = NavigationPath()
    @State private var programLoading: Bool = false
    @State private var showWinetricksSheet: Bool = false
    @State private var showDuplicate: Bool = false
    @State private var toast: ToastData?
    /// Launches the ``ProcessRegistry`` tracks for this bottle, for the Processes badge.
    @State private var trackedProcessCount: Int = 0

    private let gridLayout = [GridItem(.adaptive(minimum: 100, maximum: .infinity))]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVGrid(columns: gridLayout, alignment: .center) {
                    ForEach(bottle.pinnedPrograms, id: \.id) { pinnedProgram in
                        PinView(
                            bottle: bottle,
                            program: pinnedProgram.program,
                            pin: pinnedProgram.pin,
                            path: $path,
                            toast: $toast
                        )
                    }
                    PinAddView(bottle: bottle)
                }
                .padding()
                Form {
                    NavigationLink(value: BottleStage.programs) {
                        Label("tab.programs", systemImage: "list.bullet")
                    }
                    .accessibilityIdentifier("nav.installedPrograms")
                    NavigationLink(value: BottleStage.config) {
                        Label("tab.config", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("nav.bottleConfiguration")
                    NavigationLink(value: BottleStage.processes) {
                        HStack {
                            Label("tab.processes", systemImage: "hockey.puck.circle")
                            if trackedProcessCount > 0 {
                                Text("\(trackedProcessCount)")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue.opacity(0.15))
                                    .clipShape(Capsule())
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .accessibilityIdentifier("nav.runningProcesses")
                    NavigationLink(value: BottleStage.gameConfigs) {
                        Label("tab.gameConfigs", systemImage: "gamecontroller")
                    }
                    .accessibilityIdentifier("nav.gameConfigurations")
                    if let previewCache, previewCache.bottle == bottle.url {
                        MapPreviewRepair(cache: previewCache).id(previewCache)
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
            }
            .bottomBar {
                BottleActionBar(
                    bottle: bottle,
                    showWinetricksSheet: $showWinetricksSheet,
                    programLoading: $programLoading,
                    toast: $toast,
                    onLaunch: updateStartMenu
                )
            }
            .task {
                await updateStartMenu()
            }
            .task(id: bottle.url) {
                trackedProcessCount = ProcessRegistry.shared.getProcessCount(for: bottle)
                await observePreviewCache(in: bottle.url)
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessRegistry.didChangeNotification)) { note in
                guard note.userInfo?[ProcessRegistry.bottleURLKey] as? URL == bottle.url else { return }
                trackedProcessCount = ProcessRegistry.shared.getProcessCount(for: bottle)
            }
            .disabled(!bottle.isAvailable)
            .navigationTitle(bottle.settings.name)
            .navigationSubtitle(
                bottle.settings.graphicsBackend == .recommended
                    ? String(
                        localized: "bottle.subtitle.autoBackend \(GraphicsBackendResolver.resolve().displayName)"
                    )
                    : ""
            )
            .accessibilityIdentifier("bottleDetail")
            .toast($toast)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("button.duplicateBottle", systemImage: "doc.on.doc") {
                        showDuplicate = true
                    }
                    .disabled(bottle.inFlight)
                }
            }
            .sheet(isPresented: $showWinetricksSheet) {
                WinetricksView(bottle: bottle)
            }
            .sheet(isPresented: $showDuplicate) {
                RenameView(
                    "duplicate.bottle.title",
                    name: BottleOperations.nextDuplicateName(
                        baseName: bottle.settings.name,
                        existingNames: BottleVM.shared.bottles.map(\.settings.name)
                    ),
                    confirmTitle: "duplicate.bottle.confirm"
                ) { newName in
                    Task {
                        do {
                            _ = try await bottle.duplicate(newName: newName)
                            await MainActor.run {
                                withAnimation {
                                    toast = ToastData(
                                        message: String(
                                            format: String(localized: "status.duplicateSuccess %@"),
                                            newName
                                        ),
                                        style: .success
                                    )
                                }
                            }
                        } catch {
                            await MainActor.run {
                                withAnimation {
                                    toast = ToastData(
                                        message: String(
                                            format: String(localized: "status.duplicateFailed %@"),
                                            error.localizedDescription
                                        ),
                                        style: .error
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: bottle.settings) { oldValue, newValue in
                guard oldValue != newValue else { return }
                // Trigger a reload
                BottleVM.shared.bottles = BottleVM.shared.bottles
            }
            .navigationDestination(for: BottleStage.self) { stage in
                switch stage {
                case .config:
                    ConfigView(bottle: bottle)
                case .programs:
                    ProgramsView(
                        bottle: bottle, path: $path
                    )
                case .processes:
                    RunningProcessesView(bottle: bottle)
                case .gameConfigs:
                    GameConfigurationView(bottle: bottle)
                }
            }
            .navigationDestination(for: Program.self) { program in
                ProgramView(program: program) {
                    // Open the bottle's configuration on top of the program,
                    // so Back returns to it.
                    path.append(BottleStage.config)
                }
            }
        }
    }
}

extension BottleView {
    private func observePreviewCache(in url: URL) async {
        while !Task.isCancelled {
            do {
                let cache = try await CnCMapPreviews.Cache.find(in: url)
                guard !Task.isCancelled else { return }
                if previewCache != cache { previewCache = cache }
            } catch {
                // Keep the current selection during transient access failures.
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Rescans the bottle and pins the programs of shortcuts that installers
    /// added since the last check (see ``StartMenuShortcutSync``).
    private func updateStartMenu() async {
        await bottle.updateInstalledPrograms()
        if StartMenuShortcutSync.sync(bottle: bottle, wineUsername: bottle.wineUsername) {
            // Pins outside Program Files only show up once the list is rebuilt.
            await bottle.updateInstalledPrograms()
        }
    }
}

/// A short, user-initiated session covers downloads while browsing User Maps.
private struct MapPreviewRepair: View {
    let cache: CnCMapPreviews.Cache
    @State private var active = false
    @State private var failed = false
    @State private var repaired = 0
    @State private var pending = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("cnc.repair", isOn: $active)
            Text("cnc.repair.help")
                .font(.caption)
                .foregroundStyle(.secondary)
            if active || repaired > 0 {
                Text("cnc.repair.count \(repaired)")
            }
            if pending > 0 {
                Text("cnc.repair.pending \(pending)").foregroundStyle(.orange)
            }
            if failed {
                Text("cnc.repair.failed").foregroundStyle(.red)
            }
        }
        .task(id: active) {
            guard active, !Task.isCancelled else { return }
            await runRepair()
        }
    }

    private func runRepair() async {
        failed = false
        repaired = 0
        pending = 0
        do {
            let catalog = try await CnCMapPreviews.load()
            let end = ContinuousClock.now + .seconds(120)
            var interval = 1
            repeat {
                let pass = try await catalog.repair(in: cache)
                try Task.checkCancellation()
                repaired += pass.changed
                pending = pass.failed
                // New previews arrive as the player pages through User Maps.
                interval = pass.changed > 0 ? 1 : min(interval * 2, 5)
                try await Task.sleep(until: min(end, .now + .seconds(interval)), clock: .continuous)
            } while ContinuousClock.now < end
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
        if !Task.isCancelled { active = false }
    }
}
