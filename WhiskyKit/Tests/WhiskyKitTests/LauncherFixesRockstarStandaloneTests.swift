//
//  LauncherFixesRockstarStandaloneTests.swift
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
@testable import WhiskyKit
import XCTest

// MARK: - Rockstar in a bottle without Steam (#408)

/// With the GPTK payload, `Launcher.exe` draws only on Wine's own `d3d11` in
/// `system32`, which Whisky puts there only while the bottle's programs don't
/// all load DXVK. The Rockstar profile used to put the whole bottle on DXVK,
/// so the launcher never drew in a bottle of its own.
final class LauncherFixesRockstarStandaloneTests: LauncherFixesTestCase {
    let rockstarExe = URL(fileURLWithPath: "C:/Program Files/Rockstar Games/Launcher/Launcher.exe")

    /// A bottle with Rockstar's profile applied by detection, Steam absent.
    @MainActor
    private func rockstarBottle(over recommendedBackend: GraphicsBackend) -> Bottle {
        let bottle = makeBottle()
        bottle.settings.launcherCompatibilityMode = true
        XCTAssertTrue(
            LauncherFixes.detectAndApply(from: rockstarExe, for: bottle, recommendedBackend: recommendedBackend)
        )
        return bottle
    }

    /// Whether every program in `bottle` loads `d3d11` native first, the check
    /// that keeps the swap from being made.
    @MainActor
    private func bottleUsesNativeD3D11(_ bottle: Bottle, payloadDeployed: Bool) -> Bool {
        Wine.rockstarBottleUsesNativeD3D11(
            bottle: bottle, recommendedBackend: payloadDeployed ? .d3dMetal : .dxmt,
            builtinD3D12IsD3DMetal: payloadDeployed
        )
    }

    @MainActor
    func testOverD3DMetalTheBottleStaysOnRecommended() throws {
        let bottle = rockstarBottle(over: .d3dMetal)

        XCTAssertEqual(bottle.settings.detectedLauncher, .rockstar)
        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
        XCTAssertFalse(bottle.settings.launcherSwitchedBackend)
        XCTAssertEqual(try persistedSettings().graphicsBackend, .recommended)
        // So the swap can give Launcher.exe Wine's d3d11.
        XCTAssertFalse(bottleUsesNativeD3D11(bottle, payloadDeployed: true))
    }

    @MainActor
    func testAutoEnableDXVKAddsNoBottleWideDXVKWithThePayload() {
        // Even a bottle already on another backend gets no DXVK preset from
        // the launcher layer while the payload is deployed.
        let bottle = rockstarBottle(over: .d3dMetal)
        bottle.settings.graphicsBackend = .d3dMetal
        XCTAssertTrue(bottle.settings.autoEnableDXVK)

        XCTAssertFalse(bottle.settings.launcherForcesDXVK(builtinD3D12IsD3DMetal: true))
        XCTAssertFalse(bottleUsesNativeD3D11(bottle, payloadDeployed: true))
        // Without the payload the preset is still there.
        XCTAssertTrue(bottle.settings.launcherForcesDXVK(builtinD3D12IsD3DMetal: false))
        XCTAssertTrue(bottleUsesNativeD3D11(bottle, payloadDeployed: false))
    }

    @MainActor
    func testWithoutThePayloadTheSwitchIsMarkedAsTheProfiles() throws {
        let bottle = rockstarBottle(over: .dxmt)

        XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
        XCTAssertTrue(bottle.settings.launcherSwitchedBackend)
        XCTAssertTrue(try persistedSettings().launcherSwitchedBackend)

        // Once the payload is installed, the bottle goes back to Recommended.
        XCTAssertTrue(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))
        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
        XCTAssertEqual(bottle.settings.detectedLauncher, .rockstar)
        XCTAssertTrue(bottle.settings.launcherBackendResetNotice)
    }

    @MainActor
    func testWithAutoEnableDXVKOffNothingSwitches() {
        let bottle = makeBottle()
        bottle.settings.launcherCompatibilityMode = true
        bottle.settings.autoEnableDXVK = false

        LauncherFixes.apply(to: bottle, launcher: .rockstar, recommendedBackend: .dxmt)

        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
        XCTAssertFalse(bottle.settings.launcherSwitchedBackend)
    }

    @MainActor
    func testAForcedApplyOverD3DMetalPutsTheProfilesDXVKBack() throws {
        let bottle = makeBottle()
        bottle.settings.detectedLauncher = .rockstar
        bottle.settings.graphicsBackend = .dxvk
        bottle.settings.launcherSwitchedBackend = true

        LauncherFixes.apply(to: bottle, launcher: .rockstar, force: true, recommendedBackend: .d3dMetal)

        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
        XCTAssertTrue(bottle.settings.launcherBackendResetNotice)
        XCTAssertEqual(try persistedSettings().graphicsBackend, .recommended)
    }

    @MainActor
    func testADXVKTheUserPickedStays() {
        let bottle = makeBottle()
        bottle.settings.graphicsBackend = .dxvk

        for force in [false, true] {
            LauncherFixes.apply(to: bottle, launcher: .rockstar, force: force, recommendedBackend: .d3dMetal)
            XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
            XCTAssertFalse(bottle.settings.launcherBackendResetNotice)
        }
    }

    // MARK: - Bottles an older Rockstar profile switched

    /// A bottle as 3.10.4's Rockstar profile left it, stamped 3.
    @MainActor
    private func makeOldRockstarBottle() -> Bottle {
        let bottle = makeBottle()
        bottle.settings.launcherCompatibilityMode = true
        bottle.settings.detectedLauncher = .rockstar
        bottle.settings.graphicsBackend = .dxvk
        bottle.settings.launcherBackendMigration = 3
        return Bottle(bottleUrl: bottleURL)
    }

    @MainActor
    func testAnOldProfileSwitchGoesBackOverD3DMetal() throws {
        let bottle = makeOldRockstarBottle()

        XCTAssertTrue(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))

        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
        XCTAssertEqual(bottle.settings.detectedLauncher, .rockstar)
        let persisted = try persistedSettings()
        XCTAssertEqual(persisted.graphicsBackend, .recommended)
        XCTAssertTrue(persisted.launcherBackendResetNotice)
        XCTAssertEqual(persisted.launcherBackendMigration, LauncherBackendMigration.current)
    }

    @MainActor
    func testAnOldProfileSwitchWaitsForThePayload() throws {
        let bottle = makeOldRockstarBottle()

        XCTAssertFalse(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: false))
        XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
        XCTAssertTrue(try persistedSettings().launcherSwitchedBackend)

        XCTAssertTrue(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))
        XCTAssertEqual(bottle.settings.graphicsBackend, .recommended)
    }

    @MainActor
    func testWithAutoEnableDXVKOffTheDXVKIsTheUsers() {
        // The profile never switched the backend then.
        let bottle = makeOldRockstarBottle()
        bottle.settings.autoEnableDXVK = false

        XCTAssertFalse(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))

        XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
        XCTAssertFalse(bottle.settings.launcherSwitchedBackend)
    }

    @MainActor
    func testManualModeIsNotGuessedAt() {
        let bottle = makeOldRockstarBottle()
        bottle.settings.launcherMode = .manual

        XCTAssertFalse(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))

        XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
    }

    @MainActor
    func testTheGuessIsMadeOnce() {
        let bottle = makeOldRockstarBottle()
        XCTAssertTrue(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))

        // DXVK picked again afterwards is the user's.
        bottle.settings.graphicsBackend = .dxvk
        XCTAssertFalse(LauncherBackendMigration.migrateIfNeeded(bottle, d3dMetalInstalled: true))
        XCTAssertEqual(bottle.settings.graphicsBackend, .dxvk)
    }
}
