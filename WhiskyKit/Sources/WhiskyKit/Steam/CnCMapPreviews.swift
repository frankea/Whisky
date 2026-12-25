//
//  CnCMapPreviews.swift
//  WhiskyKit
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

import Darwin
import Foundation
import zlib

/// Remastered retries complete radar images when their file dates differ
/// from the Workshop update time. Keep this workaround local to one bottle.
public struct CnCMapPreviews: Sendable {
    private let updates: [String: Int]

    public struct Cache: Hashable, Sendable {
        public let bottle: URL
        let directory: URL

        // Whisky can link one profile name to another. Select the physical
        // profile and never follow a redirected Documents directory.
        public static func find(in bottle: URL) async throws -> Self? {
            let users = bottle.appending(path: "drive_c/users")
            let profiles = try FileManager.default.contentsOfDirectory(
                at: users, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )
            let preferred = WinePrefixValidation.detectWineUsername(in: users)
            let ordered = profiles.sorted { left, right in
                if left.lastPathComponent == preferred { return right.lastPathComponent != preferred }
                if right.lastPathComponent == preferred { return false }
                return left.path < right.path
            }
            for profile in ordered where profile.lastPathComponent != "Public" {
                let directory = profile.appending(path: "Documents/CnCRemastered/Custom_Map_Previews")
                let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                if folder >= 0 {
                    close(folder)
                    return Self(bottle: bottle, directory: directory)
                }
                let code = errno
                if code != ENOENT, code != ENOTDIR, code != ELOOP {
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
            }
            return nil
        }
    }

    public struct Pass: Sendable {
        public fileprivate(set) var changed = 0
        public fileprivate(set) var failed = 0
    }

    public static func load() async throws -> Self {
        guard let url = URL(string: "https://workshop.cnctdra.ea.com/metadata/pg_workshop.json.gz") else {
            throw URLError(.badURL)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        try Task.checkCancellation()
        return try Self(catalog: file)
    }

    private struct Catalog: Decodable {
        let pgWorkshop: [String: Entry]
    }

    private struct Entry: Decodable {
        let pgmSmallRadarMap: String?
        let timeUpdated: Int?
    }

    init(catalog: URL) throws {
        // gzread also handles a response already decoded by the URL loader.
        guard let stream = gzopen(catalog.path, "rb") else { throw CocoaError(.fileReadUnknown) }
        defer { gzclose(stream) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = gzread(stream, &buffer, UInt32(buffer.count))
            guard count >= 0, data.count + Int(count) <= 96 * 1_024 * 1_024 else {
                throw URLError(.cannotDecodeContentData)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(Int(count)))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entries = try decoder.decode(Catalog.self, from: data).pgWorkshop
        let pattern = try Regex("^UGC_[0-9A-F]{16}_[0-9A-F]{16}_RADAR_SMALL[.]TGA$")
        let now = Int(Date().timeIntervalSince1970)
        var dates = [String: Int]()
        for entry in entries.values {
            guard let name = entry.pgmSmallRadarMap, let seconds = entry.timeUpdated,
                  seconds > 0, seconds <= now, name.wholeMatch(of: pattern) != nil
            else { continue }
            dates[name] = max(dates[name] ?? 0, seconds)
        }
        guard !dates.isEmpty else { throw URLError(.cannotParseResponse) }
        updates = dates
    }

    public func repair(in cache: Cache) async throws -> Pass {
        let directory = cache.directory
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(folder) }
        var pass = Pass()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            try Task.checkCancellation()
            guard let seconds = updates[name] else { continue }
            let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else {
                let code = errno
                if code != ENOENT, code != ELOOP { pass.failed += 1 }
                continue
            }
            defer { close(file) }
            do {
                if try Self.align(file, to: seconds) { pass.changed += 1 }
            } catch {
                pass.failed += 1
            }
        }
        return pass
    }

    private static func align(_ file: Int32, to seconds: Int) throws -> Bool {
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size == 18 + 128 * 128 * 4
        else { return false }
        // An older cached revision must still be downloaded by the game.
        guard info.st_mtimespec.tv_sec >= seconds else { return false }
        let dates = [info.st_birthtimespec, info.st_mtimespec]
        guard dates.contains(where: { $0.tv_sec != seconds || $0.tv_nsec != 0 }) else { return false }

        // Only touch complete, uncompressed 128x128 BGRA radar previews.
        let expected: [UInt8] = [0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 0, 128, 0, 32, 40]
        var header = [UInt8](repeating: 0, count: expected.count)
        guard read(file, &header, expected.count) == expected.count, header == expected else { return false }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME)
        let date = timespec(tv_sec: seconds, tv_nsec: 0)
        var values = [date, date]
        guard fsetattrlist(file, &attributes, &values, 2 * MemoryLayout<timespec>.stride, 0) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        return true
    }
}
