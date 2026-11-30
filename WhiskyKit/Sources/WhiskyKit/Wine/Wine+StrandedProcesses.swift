//
//  Wine+StrandedProcesses.swift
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
import os

/// Finds and stops Wine processes whose wineserver has exited.
///
/// Every Wine process in a bottle is a client of that bottle's wineserver, and
/// maps shared memory files from the server's folder
/// (`/tmp/.wine-<uid>/server-<device>-<inode>`). When the wineserver dies and
/// leaves clients behind, they can never be signalled or stopped through Wine
/// again: `wineserver -k` finds no server, and the app reads the bottle as idle.
/// Some of them spin instead of exiting (a Steam client ran at two full cores
/// for a week this way). Nothing such a process waits on can happen any more,
/// so stopping it loses nothing.
///
/// A process counts as stranded only when no wineserver holds the folder's
/// `lock` file (the lock a running wineserver keeps for its whole life) and the
/// process maps a file from that folder.
public enum StrandedWineProcesses {
    private static let logger = Logger(subsystem: Bundle.whiskyBundleIdentifier, category: "StrandedWineProcesses")

    /// The wineserver folder for a prefix: `server-<device>-<inode>` in hex,
    /// after the prefix folder it resolves to.
    ///
    /// - Returns: The folder, or `nil` when the prefix can't be read.
    public static func serverFolder(forPrefix prefixURL: URL, root: URL = Wine.wineserverRoot) -> URL? {
        var info = stat()
        // stat, not lstat: Wine names the folder after the prefix it resolves to.
        guard stat(prefixURL.path(percentEncoded: false), &info) == 0 else { return nil }
        // Wine prints both as `%llx` of the values widened to 64 bits.
        let device = UInt64(bitPattern: Int64(info.st_dev))
        let name = "server-\(String(device, radix: 16))-\(String(UInt64(info.st_ino), radix: 16))"
        return root.appending(path: name, directoryHint: .isDirectory)
    }

    /// Whether a running wineserver holds the folder's `lock` file.
    ///
    /// A wineserver takes a write lock on `lock` when it starts and keeps it
    /// until it exits; `wineserver -k` finds the server to kill the same way.
    /// The lock goes away with the process however it ends, even on SIGKILL.
    /// A missing `lock` file means no server. Anything that can't be checked
    /// counts as a running server, so nothing is stopped on a guess.
    public static func serverHoldsLock(in folder: URL) -> Bool {
        let lockFile = open(folder.appending(path: "lock").path(percentEncoded: false), O_RDONLY)
        // Only a missing lock file means no server; any other failure is unknown, so assume one runs.
        guard lockFile >= 0 else { return errno != ENOENT }
        defer { close(lockFile) }
        var query = flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        query.l_start = 0
        query.l_len = 0
        // F_GETLK only reports a lock another process holds; Whisky never takes this one.
        guard fcntl(lockFile, F_GETLK, &query) == 0 else { return true }
        return query.l_type != Int16(F_UNLCK)
    }

    /// Whether an executable path is one of Wine's loaders, which every Wine
    /// process runs as (whatever Windows program it hosts).
    static func isWineLoader(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return ["wine", "wine64", "wine-preloader", "wine64-preloader"].contains(name)
    }

    /// Whether any of `paths` lies inside `folderPath` (a resolved path, no
    /// trailing slash).
    static func mapsFile(in folderPath: String, paths: some Sequence<String>) -> Bool {
        let prefix = folderPath + "/"
        return paths.contains { $0.hasPrefix(prefix) }
    }

    /// The PIDs of this user's Wine processes that map a file from `folder`.
    public static func clients(of folder: URL) -> [pid_t] {
        // realpath, not resolvingSymlinksInPath: Foundation turns /private/tmp back
        // into /tmp, while the kernel reports mapped files by their real path.
        guard let resolved = realpath(folder.path(percentEncoded: false), nil) else { return [] }
        let folderPath = String(cString: resolved)
        free(resolved)
        let ownPID = getpid()
        let uid = getuid()
        return allPIDs().filter { pid in
            guard pid > 0, pid != ownPID, owner(of: pid) == uid,
                  let path = executablePath(of: pid), isWineLoader(path)
            else { return false }
            return mapsFile(in: folderPath, paths: mappedFilePaths(of: pid))
        }
    }

    /// Stops the Wine processes a dead wineserver left behind in a prefix.
    ///
    /// Does nothing while a wineserver holds the prefix's lock: its clients are
    /// alive and Wine itself stops them.
    ///
    /// - Returns: The PIDs it sent SIGKILL to.
    @discardableResult
    public static func stop(inPrefix prefixURL: URL, root: URL = Wine.wineserverRoot) -> [pid_t] {
        guard let folder = serverFolder(forPrefix: prefixURL, root: root),
              FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)),
              !serverHoldsLock(in: folder)
        else { return [] }
        var stopped: [pid_t] = []
        for pid in clients(of: folder) {
            // Checked again per process: a wineserver starting for a new launch takes the lock first.
            guard !serverHoldsLock(in: folder) else { break }
            if kill(pid, SIGKILL) == 0 {
                stopped.append(pid)
                let bottle = prefixURL.lastPathComponent
                logger.notice("Stopped stranded Wine process \(pid) in \(bottle, privacy: .public)")
            }
        }
        return stopped
    }

    // MARK: - libproc

    private static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    private static func owner(of pid: pid_t) -> uid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbsi_uid
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The paths of the files a process maps, one per mapped region.
    private static func mappedFilePaths(of pid: pid_t) -> [String] {
        var paths: [String] = []
        var address: UInt64 = 0
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        // Bounded so a process whose map changes under us can't keep this going.
        for _ in 0 ..< 100_000 {
            var info = proc_regionwithpathinfo()
            guard proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &info, size) == size else { break }
            let path = withUnsafeBytes(of: info.prp_vip.vip_path) { raw in
                String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8)
            }
            if let path, !path.isEmpty { paths.append(path) }
            let next = info.prp_prinfo.pri_address &+ info.prp_prinfo.pri_size
            guard next > address else { break }
            address = next
        }
        return paths
    }
}
