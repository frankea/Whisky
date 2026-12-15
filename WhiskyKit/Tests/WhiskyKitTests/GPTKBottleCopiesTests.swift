//
//  GPTKBottleCopiesTests.swift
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

/// A bottle's own copies of the payload's DLLs following the runtime after the
/// payload changes, frankea/Whisky#463.
@Suite("GPTK Bottle Copies Tests", .serialized)
struct GPTKBottleCopiesTests {
    private let fixture: GPTKInterposerFixture

    init() throws {
        fixture = try GPTKInterposerFixture()
    }

    private func system32(of bottle: URL) -> URL {
        bottle.appending(path: "drive_c").appending(path: "windows").appending(path: "system32")
    }

    private func contents(of folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
    }

    /// The refresh itself, without the try-lock: other GPTK suites hold
    /// ``GPTKImporter/mutationLock`` while they run in parallel, and the
    /// launch-time entry point steps aside for them by design.
    @discardableResult
    private func refresh(_ bottle: URL, fromLibraryFolder runtime: URL) -> [String] {
        GPTKImporter.refreshPayloadCopiesHoldingLock(inBottle: bottle, fromLibraryFolder: runtime)
    }

    /// What a prefix update does: every builtin in the runtime's PE directory
    /// copied into the bottle's `system32`.
    private func updatePrefix(_ bottle: URL, from runtime: URL) throws {
        let fileManager = FileManager.default
        let peDir = fixture.peDir(of: runtime)
        for name in try contents(of: peDir) {
            let target = system32(of: bottle).appending(path: name)
            try? fileManager.removeItem(at: target)
            try fileManager.copyItem(at: peDir.appending(path: name), to: target)
        }
    }

    /// The #463 setup: GPTK 4.0 beta 2 deployed with both interposers in, a
    /// bottle whose prefix was updated then, and the runtime then moved to a
    /// payload the interposers are not validated on.
    private func makeBottleLeftBehind() throws -> (runtime: URL, bottle: URL) {
        let (_, runtime) = try fixture.makePreGateDeploy(version: GPTKInterposerFixture.validatedVersion)
        #expect(GPTKImporter.isVideoProcessorInstalled(inLibraryFolder: runtime))
        let bottle = try fixture.makeBottle()
        try updatePrefix(bottle, from: runtime)

        try fixture.setFrameworkVersion("4.0b4", inExternal: fixture.external(of: runtime))
        GPTKImporter.ensureVideoProcessorInstalled(
            bottles: [bottle], inLibraryFolder: runtime, usingStore: fixture.tempDir.appending(path: "store")
        )
        #expect(!GPTKImporter.isVideoProcessorInstalled(inLibraryFolder: runtime))
        return (runtime, bottle)
    }

    @Test("A bottle updated while the interposers were in gets the runtime's DLLs back once they are out")
    func replacesInterposerCopies() throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        let videoProcessor = GPTKImporter.videoProcessorInterposer
        let dxgi = GPTKImporter.dxgiVersionInterposer
        // the bottle still has the shims as its d3d12 and dxgi, the #463 state
        for interposer in [videoProcessor, dxgi] {
            let copy = system32(of: bottle).appending(path: interposer.slotName)
            let shim = GPTKImporter.shim(for: interposer, inLibraryFolder: runtime)
            #expect(try Data(contentsOf: copy) == Data(contentsOf: shim))
        }

        let changed = refresh(bottle, fromLibraryFolder: runtime)

        for interposer in [videoProcessor, dxgi] {
            let copy = system32(of: bottle).appending(path: interposer.slotName)
            let runtimeFile = fixture.peDir(of: runtime).appending(path: interposer.slotName)
            #expect(try Data(contentsOf: copy) == Data(contentsOf: runtimeFile))
            #expect(!fixture.exists(system32(of: bottle).appending(path: interposer.renamedName)))
        }
        #expect(Set(changed) == ["d3d12.dll", "dxgi.dll", "d3dmt.dll", "dxgm.dll"])
    }

    @Test("A bottle already in step with the runtime is left as it is")
    func leavesMatchingCopies() throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        refresh(bottle, fromLibraryFolder: runtime)

        #expect(refresh(bottle, fromLibraryFolder: runtime).isEmpty)
    }

    @Test("Going back to the validated payload brings the interposers' copies back too")
    func followsTheInterposersBackIn() throws {
        let (_, runtime) = try fixture.makePreGateDeploy(version: GPTKInterposerFixture.validatedVersion)
        let bottle = try fixture.makeBottle()
        // a bottle from before the interposers: the forwarders, no renamed copy
        for name in GPTKImporter.forwarderDLLNames {
            var stale = fakePE(builtin: true)
            stale.append(Data("an older payload".utf8))
            try stale.write(to: system32(of: bottle).appending(path: name))
        }

        refresh(bottle, fromLibraryFolder: runtime)

        let d3d12 = system32(of: bottle).appending(path: "d3d12.dll")
        let shim = GPTKImporter.shim(for: GPTKImporter.videoProcessorInterposer, inLibraryFolder: runtime)
        #expect(try Data(contentsOf: d3d12) == Data(contentsOf: shim))
        // and the placeholders each interposer reaches the renamed DLL through
        for interposer in GPTKImporter.interposers {
            let slot = system32(of: bottle).appending(path: interposer.slotName)
            let shim = GPTKImporter.shim(for: interposer, inLibraryFolder: runtime)
            #expect(try Data(contentsOf: slot) == Data(contentsOf: shim))
            let renamed = fixture.peDir(of: runtime).appending(path: interposer.renamedName)
            let placeholder = system32(of: bottle).appending(path: interposer.renamedName)
            #expect(try Data(contentsOf: placeholder) == Data(contentsOf: renamed))
        }
    }

    @Test("A native DLL under one of the names is left alone", arguments: ["d3d12.dll", "d3dmt.dll", "nvngx.dll"])
    func leavesNativeDLLs(name: String) throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        let copy = system32(of: bottle).appending(path: name)
        var native = fakePE(builtin: false)
        native.append(Data("someone's own".utf8))
        try? FileManager.default.removeItem(at: copy)
        try native.write(to: copy)

        refresh(bottle, fromLibraryFolder: runtime)

        #expect(try Data(contentsOf: copy) == native)
    }

    @Test("A stale bridge copy goes when the runtime has no bridge, and follows it when it has one")
    func refreshesBridgeCopies() throws {
        let runtime = try fixture.makeRuntimeTree()
        let bottle = try fixture.makeBottle()
        var stale = fakePE(builtin: true)
        stale.append(Data("beta 2's bridge".utf8))
        let nvngx = system32(of: bottle).appending(path: GPTKImporter.metalFXBridgeName)
        let nvapi = system32(of: bottle).appending(path: GPTKImporter.nvapiBridgeName)
        try stale.write(to: nvngx)
        try stale.write(to: nvapi)
        var current = fakePE(builtin: true)
        current.append(Data("the runtime's nvapi64".utf8))
        try current.write(to: fixture.peDir(of: runtime).appending(path: GPTKImporter.nvapiBridgeName))

        refresh(bottle, fromLibraryFolder: runtime)

        #expect(!fixture.exists(nvngx))
        #expect(try Data(contentsOf: nvapi) == current)
    }

    @Test("A copy of a DLL Wine ships stays when the runtime is missing it", arguments: ["d3d12.dll", "nvapi64.dll"])
    func keepsWhatTheRuntimeShouldHave(name: String) throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        try? FileManager.default.removeItem(at: fixture.peDir(of: runtime).appending(path: name))
        #expect(!fixture.exists(fixture.peDir(of: runtime).appending(path: name)))
        let copy = system32(of: bottle).appending(path: name)
        if !fixture.exists(copy) {
            try fakePE(builtin: true).write(to: copy)
        }
        let before = try Data(contentsOf: copy)

        let changed = refresh(bottle, fromLibraryFolder: runtime)

        #expect(!changed.contains(name))
        #expect(try Data(contentsOf: copy) == before)
        // The renamed copy goes once the runtime is whole, and stays while a
        // forwarder is missing: the bottle's d3d12 shim still forwards to it.
        let d3dmt = system32(of: bottle).appending(path: "d3dmt.dll")
        #expect(fixture.exists(d3dmt) == GPTKImporter.forwarderDLLNames.contains(name))
    }

    @Test("An interposer's renamed DLL stays while the bottle's slot cannot follow the runtime")
    func keepsTheShimsTarget() throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        let fileManager = FileManager.default
        let d3d12 = system32(of: bottle).appending(path: "d3d12.dll")
        let dxgi = system32(of: bottle).appending(path: "dxgi.dll")
        // d3d12's write fails; the runtime's dxgi is not a builtin to copy
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: d3d12.path(percentEncoded: false))
        defer {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: d3d12.path(percentEncoded: false))
        }
        let runtimeDXGI = fixture.peDir(of: runtime).appending(path: "dxgi.dll")
        try fileManager.removeItem(at: runtimeDXGI)
        try fakePE(builtin: false).write(to: runtimeDXGI)

        let changed = refresh(bottle, fromLibraryFolder: runtime)

        #expect(changed.isEmpty)
        #expect(fixture.exists(system32(of: bottle).appending(path: "d3dmt.dll")))
        #expect(fixture.exists(system32(of: bottle).appending(path: "dxgm.dll")))
        #expect(try Data(contentsOf: dxgi) != Data(contentsOf: runtimeDXGI))
    }

    @Test("An interposer's renamed DLL stays while the runtime has the shim but has lost the DLL")
    func keepsTheTargetTheRuntimeLost() throws {
        let (_, runtime) = try fixture.makePreGateDeploy(version: GPTKInterposerFixture.validatedVersion)
        let bottle = try fixture.makeBottle()
        try updatePrefix(bottle, from: runtime)
        for interposer in GPTKImporter.interposers {
            #expect(GPTKImporter.isInstalled(interposer, inLibraryFolder: runtime))
            try FileManager.default.removeItem(at: fixture.peDir(of: runtime).appending(path: interposer.renamedName))
        }

        let changed = refresh(bottle, fromLibraryFolder: runtime)

        #expect(changed.isEmpty)
        for interposer in GPTKImporter.interposers {
            #expect(fixture.exists(system32(of: bottle).appending(path: interposer.renamedName)))
        }
    }

    @Test("A copy is never created where the bottle has none")
    func createsNothing() throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        for name in try contents(of: system32(of: bottle)) {
            try FileManager.default.removeItem(at: system32(of: bottle).appending(path: name))
        }

        #expect(refresh(bottle, fromLibraryFolder: runtime).isEmpty)
        #expect(try contents(of: system32(of: bottle)).isEmpty)
    }

    @Test("Without a runtime nothing in the bottle is touched")
    func needsARuntime() throws {
        let bottle = try fixture.makeBottle()
        let copy = system32(of: bottle).appending(path: "d3dmt.dll")
        try fakePE(builtin: true).write(to: copy)

        let missing = fixture.tempDir.appending(path: "no-runtime")
        #expect(refresh(bottle, fromLibraryFolder: missing).isEmpty)
        #expect(fixture.exists(copy))
    }

    @Test("Nothing happens while the runtime is being changed")
    func waitsForTheRuntime() throws {
        let (runtime, bottle) = try makeBottleLeftBehind()
        // The lock is recursive, so it has to be held on another thread, and
        // the refresh only runs once that thread is known to hold it.
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        let holder = Thread {
            GPTKImporter.mutationLock.lock()
            held.signal()
            release.wait()
            GPTKImporter.mutationLock.unlock()
            released.signal()
        }
        holder.start()
        held.wait()
        defer {
            release.signal()
            released.wait()
        }

        #expect(GPTKImporter.refreshPayloadCopies(inBottle: bottle, fromLibraryFolder: runtime).isEmpty)
        #expect(fixture.exists(system32(of: bottle).appending(path: "d3dmt.dll")))
    }
}
