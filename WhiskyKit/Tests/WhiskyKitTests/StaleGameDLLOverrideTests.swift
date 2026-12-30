//
//  StaleGameDLLOverrideTests.swift
//  WhiskyKitTests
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

import Foundation
import Testing
@testable import WhiskyKit

/// A game's `AppDefaults` entry once what it was composed from changes (#470):
/// a game started from Steam's own window, not from Whisky, runs on whatever
/// its entry holds, so every launch in the bottle takes back an entry whose
/// inputs changed. Launches sync against the simulated registry, with the
/// runtime pinned.
@Suite("Stale game DLL override entries")
@MainActor
// swiftlint:disable:next type_body_length
final class StaleGameDLLOverrideTests {
    private let tempRoot: URL
    private let registry = SimulatedRegistry()
    private let game = "Among Us.exe"
    private var gameKey: String {
        Wine.DLLOverrideScope.program(game).registryKey
    }

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "stale_game_overrides_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeBottle(_ backend: GraphicsBackend) throws -> Bottle {
        let bottleURL = tempRoot.appending(path: "Bottle")
        try FileManager.default.createDirectory(
            at: bottleURL.appending(path: "drive_c/windows/system32"), withIntermediateDirectories: true
        )
        let bottle = Bottle(bottleUrl: bottleURL)
        bottle.settings.graphicsBackend = backend
        return bottle
    }

    private func makeExecutable(_ relativePath: String, in bottle: Bottle) throws -> URL {
        let url = bottle.url.appending(path: "drive_c").appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: url)
        return url
    }

    private func steam(in bottle: Bottle) throws -> URL {
        try makeExecutable("Program Files (x86)/Steam/steam.exe", in: bottle)
    }

    private func gameURL(in bottle: Bottle) throws -> URL {
        try makeExecutable("Program Files (x86)/Steam/steamapps/common/Among Us/\(game)", in: bottle)
    }

    private var writer: Wine.DLLOverrideWriter {
        { bottle, scopes in
            try await Wine.syncDLLOverrides(
                bottle: bottle, scopes: scopes, importer: self.registry.importer,
                currentValue: { key, name in self.registry.values(key)[name.lowercased()] }
            )
        }
    }

    /// The Library's `steam.exe -applaunch` for the game, with `plan` as its plan.
    private func libraryLaunch(
        _ bottle: Bottle, plan: ProgramOverrides? = nil, recommended: GraphicsBackend = .d3dMetal,
        writer: Wine.DLLOverrideWriter? = nil
    ) async throws {
        _ = try await Wine.prepareProgramLaunch(
            at: steam(in: bottle), args: ["-applaunch", "945360"], bottle: bottle,
            programOverrides: plan, overridesApplyToDescendants: true,
            descendantExecutables: [game], descendantExecutableURLs: [gameURL(in: bottle)],
            recommendedBackend: recommended, builtinD3D12IsD3DMetal: true,
            overrideWriter: writer ?? self.writer, importer: { _, _ in },
            rockstarRuntime: .unavailable(in: tempRoot)
        )
    }

    /// A launch of `url` itself: Steam with no game, or a program from the Programs tab.
    private func directLaunch(
        _ url: URL, _ bottle: Bottle, recommended: GraphicsBackend = .d3dMetal,
        writer: Wine.DLLOverrideWriter? = nil
    ) async throws {
        _ = try await Wine.prepareProgramLaunch(
            at: url, bottle: bottle, recommendedBackend: recommended, builtinD3D12IsD3DMetal: true,
            overrideWriter: writer ?? self.writer, importer: { _, _ in },
            rockstarRuntime: .unavailable(in: tempRoot)
        )
    }

    private func expectDXVK(_ values: [String: String], _ label: String) {
        for dll in ["d3d10core", "d3d11", "dxgi"] {
            #expect(values[dll] == "n,b", "\(label): \(dll)")
        }
    }

    private func expectNoBackend(_ values: [String: String], _ label: String) {
        for dll in ["d3d10core", "d3d11", "dxgi", "d3d9", "d3d12"] {
            #expect(values[dll] == nil, "\(label): \(dll)")
        }
    }

    private func recordedGame(_ bottle: Bottle) -> GameDLLOverrideRecord.Entry? {
        GameDLLOverrideRecord.load(from: bottle.url).entries[game.lowercased()]
    }

    // MARK: - #470

    @Test("#470: after a switch to D3DMetal, a plain Steam launch takes back the game's DXVK entry")
    func backendSwitchTakesBackGameEntry() async throws {
        let bottle = try makeBottle(.dxvk)
        try await libraryLaunch(bottle)
        expectDXVK(registry.values(gameKey), "after the Library launch")
        #expect(recordedGame(bottle) != nil)

        bottle.settings.graphicsBackend = .d3dMetal
        try await directLaunch(steam(in: bottle), bottle)

        // The game now follows the bottle, which holds D3DMetal's (empty) set.
        expectNoBackend(registry.values(gameKey), "after the plain Steam launch")
        expectNoBackend(registry.values(Wine.DLLOverrideScope.bottle.registryKey), "bottle")
        #expect(recordedGame(bottle) == nil)
        // Steam's helpers keep the NVIDIA bridge disabled.
        #expect(registry.values(Wine.DLLOverrideScope.program("steamwebhelper.exe").registryKey)["nvapi64"] == "")

        // The next Library launch writes the game's plan again, on DXVK once more.
        bottle.settings.graphicsBackend = .dxvk
        try await libraryLaunch(bottle)
        expectDXVK(registry.values(gameKey), "after the next Library launch")
        #expect(recordedGame(bottle) != nil)
    }

    @Test("Recommended resolving to another backend takes the game's entry back too")
    func recommendedResolutionChangeTakesBack() async throws {
        let bottle = try makeBottle(.recommended)
        try await libraryLaunch(bottle, recommended: .dxvk)
        expectDXVK(registry.values(gameKey), "Recommended as DXVK")

        try await directLaunch(steam(in: bottle), bottle, recommended: .d3dMetal)
        expectNoBackend(registry.values(gameKey), "Recommended as D3DMetal")
    }

    @Test("A launch of another program takes the entry back as well, not only Steam's")
    func anyLaunchInTheBottleTakesBack() async throws {
        let bottle = try makeBottle(.dxvk)
        try await libraryLaunch(bottle)
        let tool = try makeExecutable("Tools/Tool.exe", in: bottle)

        bottle.settings.graphicsBackend = .d3dMetal
        try await directLaunch(tool, bottle)
        expectNoBackend(registry.values(gameKey), "after another program's launch")
    }

    @Test("A game launched from the Programs tab is taken back once the bottle moves on")
    func directGameLaunchIsRecorded() async throws {
        let bottle = try makeBottle(.dxvk)
        try await directLaunch(gameURL(in: bottle), bottle)
        expectDXVK(registry.values(gameKey), "after the direct launch")
        #expect(recordedGame(bottle)?.program == "drive_c/Program Files (x86)/Steam/steamapps/common/Among Us/\(game)")

        bottle.settings.graphicsBackend = .d3dMetal
        try await directLaunch(steam(in: bottle), bottle)
        expectNoBackend(registry.values(gameKey), "after the switch")
    }

    // MARK: - What stays

    @Test("An unchanged bottle keeps a game's GameDB plan entry")
    func unchangedBottleKeepsPlan() async throws {
        let bottle = try makeBottle(.d3dMetal)
        var plan = ProgramOverrides()
        plan.graphicsBackend = .dxvk
        try await libraryLaunch(bottle, plan: plan)
        expectDXVK(registry.values(gameKey), "the plan's DXVK")

        try await directLaunch(steam(in: bottle), bottle)
        expectDXVK(registry.values(gameKey), "after a plain Steam launch")
        #expect(recordedGame(bottle) != nil)
    }

    @Test("A value the user wrote in the game's entry stays when Whisky takes back its own")
    func usersOwnValueStays() async throws {
        let bottle = try makeBottle(.dxvk)
        try await libraryLaunch(bottle)
        registry.set(gameKey, ["dinput8": "native"])

        bottle.settings.graphicsBackend = .d3dMetal
        try await directLaunch(steam(in: bottle), bottle)
        #expect(registry.values(gameKey) == ["dinput8": "native"])
    }

    @Test("An entry Whisky never wrote is left alone")
    func foreignEntryStays() async throws {
        let bottle = try makeBottle(.dxvk)
        let otherKey = Wine.DLLOverrideScope.program("Other.exe").registryKey
        registry.set(otherKey, ["d3d11": "n,b", "dxgi": "n,b"])
        try await libraryLaunch(bottle)

        bottle.settings.graphicsBackend = .d3dMetal
        try await directLaunch(steam(in: bottle), bottle)
        #expect(registry.values(otherKey) == ["d3d11": "n,b", "dxgi": "n,b"])
    }

    @Test("Applying a GameDB configuration to the bottle counts as a change of the game's plan")
    func appliedConfigurationChangeTakesBack() async throws {
        let bottle = try makeBottle(.d3dMetal)
        var plan = ProgramOverrides()
        plan.graphicsBackend = .dxvk
        try await libraryLaunch(bottle, plan: plan)

        try GameConfigSnapshot.save(
            GameConfigSnapshot(appliedEntryId: "among-us", appliedVariantId: "d3dmetal-(cleaner-shadows)"),
            to: bottle.url
        )
        try await directLaunch(steam(in: bottle), bottle)
        expectNoBackend(registry.values(gameKey), "after the configuration was applied")
    }

    @Test("Another game's GameDB configuration applied to the bottle keeps a game's plan entry")
    func otherGamesConfigurationKeepsPlan() async throws {
        let bottle = try makeBottle(.d3dMetal)
        var plan = ProgramOverrides()
        plan.graphicsBackend = .dxvk
        try await libraryLaunch(bottle, plan: plan)

        try GameConfigSnapshot.save(
            GameConfigSnapshot(appliedEntryId: "aoe2-de", appliedVariantId: "dxvk-+-microsoft-runtime"),
            to: bottle.url
        )
        try await directLaunch(steam(in: bottle), bottle)
        expectDXVK(registry.values(gameKey), "after another game's configuration was applied")
    }

    // MARK: - Own settings

    @Test("A game tuned in the Programs tab since its Library launch is rewritten from its own settings")
    func tunedGameIsRewritten() async throws {
        let bottle = try makeBottle(.d3dMetal)
        try await libraryLaunch(bottle)
        expectNoBackend(registry.values(gameKey), "the bottle's D3DMetal plan")

        var overrides = ProgramOverrides()
        overrides.graphicsBackend = .dxvk
        try Program(url: gameURL(in: bottle), bottle: bottle, peFile: nil).settings.overrides = overrides
        try await directLaunch(steam(in: bottle), bottle)
        expectDXVK(registry.values(gameKey), "from its own settings")
        #expect(recordedGame(bottle)?.ownSettings == true)

        // Its settings cleared again: taken back, the game follows the bottle.
        try Program(url: gameURL(in: bottle), bottle: bottle, peFile: nil).settings.overrides = ProgramOverrides()
        try await directLaunch(steam(in: bottle), bottle)
        expectNoBackend(registry.values(gameKey), "with its settings cleared")
    }

    @Test("A program outside the bottle keeps the entry its own settings wrote when another program launches")
    func ownSettingsOutsideBottleStays() async throws {
        let bottle = try makeBottle(.d3dMetal)
        let outside = tempRoot.appending(path: "Downloads/\(game)")
        try FileManager.default.createDirectory(
            at: outside.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("MZ".utf8).write(to: outside)
        var overrides = ProgramOverrides()
        overrides.graphicsBackend = .dxvk
        try Program(url: outside, bottle: bottle, peFile: nil).settings.overrides = overrides
        _ = try await Wine.prepareProgramLaunch(
            at: outside, bottle: bottle, programOverrides: overrides, recommendedBackend: .d3dMetal,
            builtinD3D12IsD3DMetal: true, overrideWriter: writer, importer: { _, _ in },
            rockstarRuntime: .unavailable(in: tempRoot)
        )
        expectDXVK(registry.values(gameKey), "from its own settings")
        #expect(recordedGame(bottle) == nil)

        try await directLaunch(steam(in: bottle), bottle)
        expectDXVK(registry.values(gameKey), "after another program's launch")
    }

    // MARK: - Record

    @Test("A failed write puts the record back, so the next launch still takes the entry back")
    func failedWriteRevertsRecord() async throws {
        let bottle = try makeBottle(.dxvk)
        try await libraryLaunch(bottle)
        let before = GameDLLOverrideRecord.load(from: bottle.url)

        bottle.settings.graphicsBackend = .d3dMetal
        await #expect(throws: CancellationError.self) {
            try await self.directLaunch(self.steam(in: bottle), bottle) { _, _ in throw CancellationError() }
        }
        #expect(GameDLLOverrideRecord.load(from: bottle.url) == before)
        expectDXVK(registry.values(gameKey), "untouched by the failed write")

        try await directLaunch(steam(in: bottle), bottle)
        expectNoBackend(registry.values(gameKey), "after the next launch")
    }

    @Test("A record that cannot be saved fails the launch before the registry is written")
    func unsavedRecordWritesNothing() async throws {
        let bottle = try makeBottle(.dxvk)
        // A folder where the record goes, so saving it fails.
        try FileManager.default.createDirectory(
            at: bottle.url.appending(path: ".dll-override-games.plist"), withIntermediateDirectories: true
        )
        await #expect(throws: (any Error).self) {
            try await self.libraryLaunch(bottle)
        }
        #expect(registry.values(gameKey).isEmpty)
    }

    @Test("Rockstar's chain executables are never recorded as games")
    func rockstarChainIsNotAGame() {
        let bottleURL = tempRoot.appending(path: "Bottle")
        for executable in LauncherType.rockstar.chainExecutables {
            #expect(Wine.gameEntry(executable, inputs: "x", program: nil, bottleURL: bottleURL) == nil, "\(executable)")
        }
        #expect(Wine.gameEntry(game, inputs: "x", program: nil, bottleURL: bottleURL) != nil)
    }

    @Test("A plan's inputs ignore the order and case its set was built in")
    func canonicalInputs() {
        #expect(Wine.canonicalDLLOverrides("dxgi=n,b;D3D11=n,b") == Wine.canonicalDLLOverrides("d3d11=n,b;dxgi=n,b"))
        #expect(Wine.canonicalDLLOverrides("d3d11=n,b") != Wine.canonicalDLLOverrides("d3d11=b"))
    }
}
