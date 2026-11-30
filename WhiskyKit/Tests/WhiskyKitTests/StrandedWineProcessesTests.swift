//
//  StrandedWineProcessesTests.swift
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

import Darwin
@testable import WhiskyKit
import XCTest

final class StrandedWineProcessesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appending(path: "StrandedWineProcessesTests-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testServerFolderNamesDeviceAndInodeInHex() throws {
        let prefix = tempDir.appending(path: "Bottle")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        var info = stat()
        XCTAssertEqual(stat(prefix.path(percentEncoded: false), &info), 0)
        let root = URL(fileURLWithPath: "/tmp/.wine-501", isDirectory: true)
        let folder = try XCTUnwrap(StrandedWineProcesses.serverFolder(forPrefix: prefix, root: root))
        let device = String(UInt64(bitPattern: Int64(info.st_dev)), radix: 16)
        XCTAssertEqual(folder.lastPathComponent, "server-\(device)-\(String(UInt64(info.st_ino), radix: 16))")
        XCTAssertEqual(folder.deletingLastPathComponent().path, root.path)
    }

    func testServerFolderIsNilForMissingPrefix() {
        XCTAssertNil(StrandedWineProcesses.serverFolder(forPrefix: tempDir.appending(path: "missing")))
    }

    func testMissingLockFileMeansNoServer() {
        XCTAssertFalse(StrandedWineProcesses.serverHoldsLock(in: tempDir))
    }

    func testUnreadableLockFileCountsAsServer() throws {
        let lock = tempDir.appending(path: "lock")
        try Data().write(to: lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lock.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path) }
        XCTAssertTrue(StrandedWineProcesses.serverHoldsLock(in: tempDir))
    }

    func testUnlockedLockFileMeansNoServer() throws {
        try Data().write(to: tempDir.appending(path: "lock"))
        XCTAssertFalse(StrandedWineProcesses.serverHoldsLock(in: tempDir))
    }

    /// A lock another process holds, the way a running wineserver holds its own.
    func testLockHeldByAnotherProcessMeansServerRunning() throws {
        let lockPath = tempDir.appending(path: "lock").path(percentEncoded: false)
        let ready = tempDir.appending(path: "ready").path(percentEncoded: false)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        holder.arguments = [
            "-MFcntl", "-e",
            // struct flock on Darwin: off_t l_start, off_t l_len, pid_t l_pid, short l_type, short l_whence.
            "open(my $f, '>', $ARGV[0]) or die; my $fl = pack('q q l s s', 0, 0, 0, F_WRLCK, SEEK_SET);"
                + " fcntl($f, F_SETLK, $fl) or die \"lock: $!\"; open(my $r, '>', $ARGV[1]); close $r; sleep 30;",
            lockPath, ready
        ]
        try holder.run()
        defer { holder.terminate() }
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "lock holder never started")
        XCTAssertTrue(StrandedWineProcesses.serverHoldsLock(in: tempDir))
        holder.terminate()
        holder.waitUntilExit()
        XCTAssertFalse(StrandedWineProcesses.serverHoldsLock(in: tempDir), "the lock goes with its process")
    }

    func testWineLoaderNames() {
        XCTAssertTrue(StrandedWineProcesses.isWineLoader("/Libraries/Wine/lib/wine/x86_64-unix/wine"))
        XCTAssertTrue(StrandedWineProcesses.isWineLoader("/Libraries/Wine/bin/wine64"))
        XCTAssertTrue(StrandedWineProcesses.isWineLoader("/opt/wine/bin/wine64-preloader"))
        XCTAssertFalse(StrandedWineProcesses.isWineLoader("/Libraries/Wine/bin/wineserver"))
        XCTAssertFalse(StrandedWineProcesses.isWineLoader("/Applications/Whisky.app/Contents/MacOS/Whisky"))
    }

    func testMapsFileMatchesOnlyInsideTheFolder() {
        let folder = "/private/tmp/.wine-501/server-100000f-4bc6024"
        XCTAssertTrue(StrandedWineProcesses.mapsFile(in: folder, paths: ["/usr/lib/dyld", "\(folder)/tmpmap-d03b1724"]))
        XCTAssertFalse(StrandedWineProcesses.mapsFile(in: folder, paths: ["\(folder)0/tmpmap-1", "/usr/lib/dyld"]))
        XCTAssertFalse(StrandedWineProcesses.mapsFile(in: folder, paths: []))
    }

    func testStopDoesNothingWithoutServerFolder() throws {
        let prefix = tempDir.appending(path: "Bottle")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        XCTAssertEqual(StrandedWineProcesses.stop(inPrefix: prefix, root: tempDir.appending(path: "root")), [])
    }

    func testClientsIgnoresProcessesThatAreNotWine() throws {
        // This test process maps files from its own temp folder but is not a Wine loader.
        let mapped = tempDir.appending(path: "tmpmap-test")
        try Data(count: 4_096).write(to: mapped)
        let handle = try FileHandle(forReadingFrom: mapped)
        defer { try? handle.close() }
        XCTAssertEqual(StrandedWineProcesses.clients(of: tempDir), [])
    }
}
