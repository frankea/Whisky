//
//  CnCMapPreviewsTests.swift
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

struct CnCMapPreviewsTests {
    private let name = "UGC_0000000000000001_0000000000000002_RADAR_SMALL.TGA"
    private let date = Date(timeIntervalSince1970: 1_600_000_000)
    private let manager = FileManager.default

    @Test func repairsOnlyCompletePreviews() async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appending(path: UUID().uuidString)
        let directory = root.appending(path: "drive_c/users/player/Documents/CnCRemastered/Custom_Map_Previews")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let catalog = root.appending(path: "catalog.json")
        let json = """
        {"pg_workshop":{"1":{"pgm_small_radar_map":"\(name)","time_updated":1600000000},"2":{}}}
        """
        try Data(json.utf8).write(to: catalog)
        let index = try CnCMapPreviews(catalog: catalog)
        let cache = try #require(await CnCMapPreviews.Cache.find(in: root))
        let file = directory.appending(path: name)
        let header = Data([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 0, 128, 0, 32, 40])
        let image = header + Data(count: 128 * 128 * 4)
        try header.write(to: file)
        #expect(try await index.repair(in: cache).changed == 0)
        try Data(count: image.count).write(to: file)
        #expect(try await index.repair(in: cache).changed == 0)
        try image.write(to: file)
        #expect(try await index.repair(in: cache).changed == 1)
        let attributes = try manager.attributesOfItem(atPath: file.path)
        #expect(attributes[.creationDate] as? Date == date)
        #expect(attributes[.modificationDate] as? Date == date)
        #expect(try Data(contentsOf: file) == image)
        #expect(try await index.repair(in: cache).changed == 0)

        try manager.setAttributes([.modificationDate: date.addingTimeInterval(-1)], ofItemAtPath: file.path)
        #expect(try await index.repair(in: cache).changed == 0)
        let outside = root.appending(path: "outside.tga")
        try image.write(to: outside)
        try manager.removeItem(at: file)
        try manager.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(try await index.repair(in: cache).changed == 0)
        try manager.removeItem(at: file)
        try manager.linkItem(at: outside, to: file)
        #expect(try await index.repair(in: cache).changed == 0)
    }

    @Test func discoversNewPhysicalProfileAndPreservesOpenError() async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appending(path: UUID().uuidString)
        let users = root.appending(path: "drive_c/users")
        try manager.createDirectory(at: users, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        #expect(try await CnCMapPreviews.Cache.find(in: root) == nil)
        let profile = users.appending(path: "player")
        let directory = profile.appending(path: "Documents/CnCRemastered/Custom_Map_Previews")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: users.appending(path: "crossover"), withDestinationURL: profile)
        let cache = try #require(await CnCMapPreviews.Cache.find(in: root))
        #expect(cache.directory.path == directory.path)
        try manager.removeItem(at: directory)
        try manager.createSymbolicLink(at: directory, withDestinationURL: root)
        #expect(try await CnCMapPreviews.Cache.find(in: root) == nil)
        let index = try makeCatalog(in: root)
        do {
            _ = try await index.repair(in: cache)
            Issue.record("Followed a replaced directory")
        } catch let error as POSIXError {
            #expect(error.code == .ELOOP || error.code == .ENOTDIR)
        }
    }

    private let other = "UGC_0000000000000001_0000000000000003_RADAR_SMALL.TGA"

    private func makeCatalog(in root: URL) throws -> CnCMapPreviews {
        let catalog = root.appending(path: "catalog.json")
        let json = """
        {"pg_workshop":{
        "1":{"pgm_small_radar_map":"\(name)","time_updated":1600000000},
        "2":{"pgm_small_radar_map":"\(other)","time_updated":1600000000}}}
        """
        try Data(json.utf8).write(to: catalog)
        return try CnCMapPreviews(catalog: catalog)
    }

    @Test func failedTimestampDoesNotDiscardOtherRepairs() async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appending(path: UUID().uuidString)
        let directory = root.appending(path: "drive_c/users/crossover/Documents/CnCRemastered/Custom_Map_Previews")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let cache = try #require(await CnCMapPreviews.Cache.find(in: root))
        let index = try makeCatalog(in: root)
        let locked = directory.appending(path: name)
        let header = Data([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 0, 128, 0, 32, 40])
        let image = header + Data(count: 128 * 128 * 4)
        try image.write(to: locked)
        try image.write(to: directory.appending(path: other))
        try manager.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        let pass = try await index.repair(in: cache)
        #expect(pass.changed == 1)
        #expect(pass.failed == 1)
        #expect(try await index.repair(in: cache).changed == 0)
    }
}
