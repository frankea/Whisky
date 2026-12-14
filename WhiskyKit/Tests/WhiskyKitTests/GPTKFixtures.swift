//
//  GPTKFixtures.swift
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

/// Builds a fake PE: 0x40 bytes of stub, then either winebuild's marker
/// (Apple's forwarders and Wine's builtins carry it) or filler (a native PE).
func fakePE(builtin: Bool) -> Data {
    var data = Data(count: 0x40)
    data.append(builtin ? Data("Wine builtin DLL".utf8) : Data(count: 16))
    data.append(Data(count: 16))
    return data
}

/// Builds a PE that is structured enough for the export name rewrite to walk:
/// a DOS header pointing at a PE32+ header, one section, and an export
/// directory whose name string sits inside it.
func fakePEWithExportName(_ name: String, builtin: Bool = true) -> Data {
    var data = Data(count: 0x400)
    func put16(_ offset: Int, _ value: Int) {
        for index in 0 ..< 2 {
            data[offset + index] = UInt8((value >> (8 * index)) & 0xFF)
        }
    }
    func put32(_ offset: Int, _ value: Int) {
        for index in 0 ..< 4 {
            data[offset + index] = UInt8((value >> (8 * index)) & 0xFF)
        }
    }

    data[0] = 0x4D
    data[1] = 0x5A
    if builtin {
        data.replaceSubrange(0x40 ..< 0x50, with: Data("Wine builtin DLL".utf8))
    }
    put32(0x3C, 0x80) // e_lfanew
    put32(0x80, 0x0000_4550) // "PE\0\0"
    put16(0x86, 1) // one section
    put16(0x94, 240) // size of the optional header
    put16(0x98, 0x20B) // PE32+, so the directories sit 112 bytes in
    put32(0x108, 0x1000) // export directory rva
    put32(0x188 + 8, 0x1000) // section virtual size
    put32(0x188 + 12, 0x1000) // section virtual address
    put32(0x188 + 20, 0x200) // section pointer to raw data
    put32(0x200 + 12, 0x1050) // the export directory's name rva
    data.replaceSubrange(0x250 ..< (0x250 + name.utf8.count), with: Data(name.utf8))
    return data
}

/// Gives a store's `d3d12.dll` a walkable export directory, so the swap under
/// test has something shaped like Apple's DLL to rename.
func makeStoreSlotRenameable(inStore store: URL, slotName: String) throws {
    try fakePEWithExportName(slotName).write(
        to: store.appending(path: "lib").appending(path: "wine")
            .appending(path: "x86_64-windows").appending(path: slotName)
    )
}

func makeStoreD3D12Renameable(inStore store: URL) throws {
    try makeStoreSlotRenameable(inStore: store, slotName: "d3d12.dll")
}

/// Puts an interposer in the runtime where the build ships one.
@discardableResult
func makeInterposerShim(
    _ interposer: GPTKInterposer, at libraryFolder: URL, marker: String = "interposer"
) throws -> URL {
    let shim = GPTKImporter.shim(for: interposer, inLibraryFolder: libraryFolder)
    try FileManager.default.createDirectory(
        at: shim.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    var data = fakePE(builtin: true)
    data.append(Data(marker.utf8))
    try data.write(to: shim)
    return shim
}

@discardableResult
func makeVideoProcessorShim(at libraryFolder: URL, marker: String = "interposer") throws -> URL {
    let shim = GPTKImporter.videoProcessorShim(inLibraryFolder: libraryFolder)
    try FileManager.default.createDirectory(
        at: shim.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    var data = fakePE(builtin: true)
    data.append(Data(marker.utf8))
    try data.write(to: shim)
    return shim
}

/// Builds `<name>.framework` in `external` with Apple's versioned layout,
/// which the validation's layout check expects.
func makeFakeFramework(named name: String, in external: URL, version: String?) throws {
    let fileManager = FileManager.default
    let framework = external.appending(path: "\(name).framework")
    let sealed = framework.appending(path: "Versions").appending(path: "A")
    let resources = sealed.appending(path: "Resources")
    try fileManager.createDirectory(at: resources, withIntermediateDirectories: true)
    try Data("fake framework binary".utf8).write(to: sealed.appending(path: name))
    let links = [
        "Versions/Current": "A",
        name: "Versions/Current/\(name)",
        "Resources": "Versions/Current/Resources"
    ]
    for (link, destination) in links {
        try fileManager.createSymbolicLink(
            atPath: framework.appending(path: link).path(percentEncoded: false),
            withDestinationPath: destination
        )
    }
    if let version {
        let plist: [String: Any] = ["CFBundleShortVersionString": version]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: resources.appending(path: "Info.plist"))
    }
}

/// Assembles Apple's `redist/lib` payload layout under `libRoot`. With
/// `withCrossArchitecture`, it has the `CrossArchitecture.framework` that
/// GPTK 4.0 beta 4 adds beside D3DMetal.
func makePayload(
    at libRoot: URL,
    version: String? = "4.0b2",
    builtinForwarders: Bool = true,
    omitting: Set<String> = [],
    unixEntriesAsFiles: Bool = false,
    withCrossArchitecture: Bool = false
) throws {
    let fileManager = FileManager.default
    let peDir = libRoot.appending(path: "wine").appending(path: "x86_64-windows")
    let unixDir = libRoot.appending(path: "wine").appending(path: "x86_64-unix")
    let external = libRoot.appending(path: "external")
    try fileManager.createDirectory(at: peDir, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: unixDir, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: external, withIntermediateDirectories: true)

    for name in GPTKImporter.forwarderDLLNames where !omitting.contains(name) {
        try fakePE(builtin: builtinForwarders).write(to: peDir.appending(path: name))
    }

    if !omitting.contains("libd3dshared.dylib") {
        try Data("fake dylib".utf8).write(to: external.appending(path: "libd3dshared.dylib"))
    }

    if !omitting.contains("D3DMetal.framework") {
        try makeFakeFramework(named: "D3DMetal", in: external, version: version)
    }
    if withCrossArchitecture {
        try makeFakeFramework(named: "CrossArchitecture", in: external, version: version)
    }

    for name in GPTKImporter.unixLibraryNames where !omitting.contains(name) {
        let entry = unixDir.appending(path: name)
        if unixEntriesAsFiles {
            try Data("resolved copy".utf8).write(to: entry)
        } else {
            try fileManager.createSymbolicLink(
                atPath: entry.path(percentEncoded: false),
                withDestinationPath: GPTKImporter.unixLinkDestination
            )
        }
    }
}

/// The import name Wine's own `d3d11` and `dxgi` carry and Apple's
/// forwarders lack, as `WineD3DSource.importsWined3d(_:)` reads it.
let wined3dImport = Data("wined3d.dll\0".utf8)

/// Assembles a minimal Wine runtime tree with builtin-marked d3d DLLs that
/// import wined3d, like Wine's own. `marker` stays the files' last bytes.
func makeRuntime(at libraryFolder: URL, marker: String = "wine original") throws {
    let fileManager = FileManager.default
    let wineLib = libraryFolder.appending(path: "Wine").appending(path: "lib")
    let peDir = wineLib.appending(path: "wine").appending(path: "x86_64-windows")
    let unixDir = wineLib.appending(path: "wine").appending(path: "x86_64-unix")
    try fileManager.createDirectory(at: peDir, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: unixDir, withIntermediateDirectories: true)
    for name in ["d3d10.dll", "d3d11.dll", "d3d12.dll", "dxgi.dll"] {
        var wineBuiltin = fakePE(builtin: true)
        wineBuiltin.append(wined3dImport)
        wineBuiltin.append(Data(marker.utf8))
        try wineBuiltin.write(to: peDir.appending(path: name))
    }
}

/// Writes the runtime version plist deploy stamps its backups against.
func writeRuntimeVersion(at libraryFolder: URL, _ major: Int, _ minor: Int, _ patch: Int) throws {
    let plist: [String: Any] = ["version": ["major": major, "minor": minor, "patch": patch]]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(
        to: libraryFolder.appending(path: "WhiskyWineVersion").appendingPathExtension("plist")
    )
}

/// Gzip-tars a minimal `Libraries` tree the way the runtime archive ships,
/// carrying the version plist and `wine64` the installer requires.
func makeLibrariesTarball(in directory: URL) throws -> URL {
    let source = directory.appending(path: "Libraries")
    let binDir = source.appending(path: "Wine").appending(path: "bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: binDir.appending(path: "wine64"))
    try writeRuntimeVersion(at: source, 3, 0, 0)
    try Data("marker".utf8).write(to: source.appending(path: "marker.txt"))

    let tarball = directory.appending(path: "archive.tar.gz")
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.currentDirectoryURL = directory
    tar.arguments = ["-czf", tarball.path(percentEncoded: false), "Libraries"]
    try tar.run()
    tar.waitUntilExit()
    return tarball
}

/// A fresh scratch directory for one GPTK test case.
func makeGPTKTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "gptk_tests_\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Hand-builds what an interrupted same-version deploy leaves behind, and
/// returns the runtime's PE directory: `d3d10.dll` swapped with its original
/// backed up, `d3d12.dll` backed up before its forwarder was copied in, and
/// `d3d11.dll` never reached, so still Wine's own with no backup.
@discardableResult
func makePartialDeploy(store: URL, runtime: URL, runtimeVersion: String) throws -> URL {
    let fileManager = FileManager.default
    let peDir = runtime.appending(path: "Wine").appending(path: "lib")
        .appending(path: "wine").appending(path: "x86_64-windows")
    let storePE = store.appending(path: "lib")
        .appending(path: "wine").appending(path: "x86_64-windows")
    let originals = store.appending(path: "originals")
    try fileManager.createDirectory(at: originals, withIntermediateDirectories: true)

    let encoder = PropertyListEncoder()
    encoder.outputFormat = .xml
    try encoder.encode(GPTKOriginalsRecord(runtimeVersion: runtimeVersion))
        .write(to: GPTKImporter.originalsRecordURL(inStore: store))

    for name in ["d3d10.dll", "d3d12.dll"] {
        try fileManager.moveItem(at: peDir.appending(path: name), to: originals.appending(path: name))
    }
    try fileManager.copyItem(
        at: storePE.appending(path: "d3d10.dll"), to: peDir.appending(path: "d3d10.dll")
    )
    return peDir
}

/// Adds Apple's MetalFX bridge to a store's payload.
///
/// ``makePayload(at:version:builtinForwarders:omitting:unixEntriesAsFiles:)``
/// leaves it out so a payload without one, which is what every GPTK before it
/// shipped, stays the default the deployment tests see.
@discardableResult
func makeStoreMetalFXBridge(inStore store: URL, marker: String = "metalfx bridge") throws -> URL {
    let dll = store.appending(path: "lib").appending(path: "wine")
        .appending(path: "x86_64-windows").appending(path: GPTKImporter.metalFXBridgeSourceName)
    var data = fakePE(builtin: true)
    data.append(Data(marker.utf8))
    try data.write(to: dll)
    return dll
}

/// A store holding a freshly imported payload, under `tempDir`.
func makeImportedStore(in tempDir: URL) throws -> URL {
    let lib = tempDir.appending(path: "payload")
    let store = tempDir.appending(path: "store")
    try makePayload(at: lib)
    let payload = try GPTKImporter.validatePayload(at: lib, isAppleSigned: { _, _ in true })
    try GPTKImporter.importPayload(payload, intoStore: store)
    return store
}
