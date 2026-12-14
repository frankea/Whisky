//
//  DiagnosticReportExportTests.swift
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

// swiftlint:disable file_length

@testable import WhiskyKit
import XCTest

/// Exports that have no crash diagnosis, and the files Report a Problem adds.
final class DiagnosticReportExportTests: XCTestCase {
    private var root = URL(filePath: "/dev/null")

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appending(path: "ReportExportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// Unpacks `zip` into `root/unpacked` and returns that folder.
    private func unpack(_ zip: URL) throws -> URL {
        let out = root.appending(path: "unpacked")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path(percentEncoded: false), out.path(percentEncoded: false)]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return out
    }

    private func files(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    private func touch(_ name: String, age: TimeInterval) throws -> URL {
        let url = root.appending(path: name)
        try Data("report for \(name)".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path(percentEncoded: false)
        )
        return url
    }

    // MARK: - Markdown

    @MainActor
    func testMarkdownWithoutACrashHasSystemInfoAndNoDiagnosis() {
        let markdown = DiagnosticExporter.generateReportMarkdown(
            diagnosis: nil, bottle: nil, program: nil, options: ExportOptions()
        )
        XCTAssertTrue(markdown.contains("## Whisky Diagnostic Report"))
        XCTAssertTrue(markdown.contains("### System Info"))
        XCTAssertTrue(markdown.contains("- **Memory:**"))
        XCTAssertFalse(markdown.contains("### Diagnosis Summary"))
        XCTAssertFalse(markdown.contains("### Bottle Config"))
    }

    @MainActor
    func testRedactedNamesLeaveTheMarkdown() throws {
        let bottleURL = root.appending(path: "Bottle")
        try FileManager.default.createDirectory(at: bottleURL, withIntermediateDirectories: true)
        let bottle = Bottle(bottleUrl: bottleURL)
        bottle.settings.name = "Private Bottle"
        let markdown = DiagnosticExporter.generateReportMarkdown(
            diagnosis: nil, bottle: bottle, program: nil, options: ExportOptions(redactedNames: ["Private Bottle"])
        )
        XCTAssertTrue(markdown.contains("### Bottle Config"))
        XCTAssertFalse(markdown.contains("Private Bottle"))
    }

    // MARK: - ZIP

    @MainActor
    func testZIPWithoutACrashOrBottleHoldsTheReportSystemInfoAndLog() async throws {
        let log = root.appending(path: "newest.log")
        try "line one\nline two".write(to: log, atomically: true, encoding: .utf8)
        let destination = root.appending(path: "Report.zip")

        try await DiagnosticExporter.exportZIP(
            diagnosis: nil,
            bottle: nil,
            program: nil,
            logFileURL: log,
            timeline: nil,
            additionalFiles: ["issue.md": "### Description\n\nIt broke"],
            to: destination
        )

        let folder = try unpack(destination)
        XCTAssertEqual(
            try files(in: folder),
            ["issue.md", "report.md", "system.json", "wine.log", "wine.tail.log"]
        )
        XCTAssertEqual(
            try String(contentsOf: folder.appending(path: "issue.md"), encoding: .utf8),
            "### Description\n\nIt broke"
        )
    }

    @MainActor
    func testZIPForAProgramLeavesRedactedNamesOutOfEveryFile() async throws {
        let bottleURL = root.appending(path: "Bottle")
        let programURL = bottleURL.appending(path: "drive_c/Secret Game/Secret Game.exe")
        try FileManager.default.createDirectory(
            at: programURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("exe".utf8).write(to: programURL)
        let bottle = Bottle(bottleUrl: bottleURL)
        bottle.settings.name = "Hidden Bottle"
        let program = Program(url: programURL, bottle: bottle)
        let log = root.appending(path: "run.log")
        try "Z:\\Hidden Bottle\\drive_c\\Secret Game\\Secret Game.exe crashed".write(
            to: log, atomically: true, encoding: .utf8
        )
        let options = ExportOptions(redactedNames: ["Hidden Bottle", "Secret Game.exe", "Secret Game"])
        let destination = root.appending(path: "Report.zip")

        try await DiagnosticExporter.exportZIP(
            diagnosis: nil, bottle: bottle, program: program, logFileURL: log, timeline: nil,
            options: options, additionalFiles: ["issue.md": "Secret Game fails in Hidden Bottle"], to: destination
        )

        let folder = try unpack(destination)
        let names = try files(in: folder)
        XCTAssertTrue(names.contains("bottle-settings.json"))
        XCTAssertTrue(names.contains("program-settings.json"))
        XCTAssertFalse(names.contains("crash.json"))
        for name in names {
            let text = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            XCTAssertFalse(text.contains("Hidden Bottle"), name)
            XCTAssertFalse(text.contains("Secret Game"), name)
        }
    }

    // MARK: - Naming

    func testArchiveNames() {
        let date = Date(timeIntervalSince1970: 0)
        let stamp = DiagnosticExporter.formatDateForFilename(date)
        XCTAssertEqual(
            DiagnosticExporter.suggestedArchiveName(
                bottleName: "My Bottle", programName: "Game.exe", options: ExportOptions(), date: date
            ),
            "Whisky-Diagnostics-My-Bottle-Game-exe-\(stamp).zip"
        )
        XCTAssertEqual(
            DiagnosticExporter.suggestedArchiveName(
                bottleName: "My Bottle", programName: "Game.exe",
                options: ExportOptions(redactedNames: ["My Bottle", "Game.exe"]), date: date
            ),
            "Whisky-Diagnostics-\(stamp).zip"
        )
        XCTAssertEqual(
            DiagnosticExporter.suggestedArchiveName(
                bottleName: nil, programName: nil, options: ExportOptions(), date: date
            ),
            "Whisky-Report-\(stamp).zip"
        )
    }

    func testExtraFileNamesStayInTheArchiveFolder() {
        XCTAssertEqual(DiagnosticExporter.sanitizedFileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(DiagnosticExporter.sanitizedFileName(".."), "extra.txt")
        XCTAssertEqual(DiagnosticExporter.sanitizedFileName("a:b.md"), "a-b.md")
    }

    // MARK: - Finding files

    func testNewestRecentWhiskyCrashReportIsPicked() throws {
        _ = try touch("Whisky-2026-11-20.ips", age: 2 * 86_400)
        let newest = try touch("Whisky-2026-11-29.ips", age: 3_600)
        _ = try touch("wine64-preloader-2026-11-30.ips", age: 60)
        _ = try touch("Whisky-notes.txt", age: 10)

        XCTAssertEqual(
            DiagnosticExporter.newestAppCrashReport(in: root)?.lastPathComponent,
            newest.lastPathComponent
        )
    }

    func testCrashReportOlderThanAWeekIsIgnored() throws {
        _ = try touch("Whisky-old.ips", age: 8 * 86_400)
        XCTAssertNil(DiagnosticExporter.newestAppCrashReport(in: root))
        XCTAssertNil(DiagnosticExporter.newestAppCrashReport(in: root.appending(path: "missing")))
    }

    func testNewestLogIsPicked() throws {
        _ = try touch("2026-11-29.log", age: 600)
        let newest = try touch("2026-11-30.log", age: 5)
        _ = try touch("notes.txt", age: 1)
        XCTAssertEqual(DiagnosticExporter.newestLog(in: root)?.lastPathComponent, newest.lastPathComponent)
    }

    func testOnlyALogInsideTheLogsFolderCountsAsTheProgramsLog() throws {
        let logs = root.appending(path: "Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let good = logs.appending(path: "run.log")
        try Data("log".utf8).write(to: good)
        let outside = try touch("secret.log", age: 0)
        let notALog = logs.appending(path: "notes.txt")
        try Data("x".utf8).write(to: notALog)
        let link = logs.appending(path: "link.log")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertTrue(DiagnosticExporter.isWhiskyLog(good, in: logs))
        XCTAssertFalse(DiagnosticExporter.isWhiskyLog(outside, in: logs))
        XCTAssertFalse(DiagnosticExporter.isWhiskyLog(notALog, in: logs))
        XCTAssertFalse(DiagnosticExporter.isWhiskyLog(link, in: logs), "a link out of the folder")
        XCTAssertFalse(DiagnosticExporter.isWhiskyLog(logs.appending(path: "gone.log"), in: logs))
        XCTAssertFalse(DiagnosticExporter.isWhiskyLog(logs.appending(path: "../secret.log"), in: logs))
    }

    /// A log's parent folder always ends in a slash, and Whisky's logs folder,
    /// `~/Library/Logs/<bundle id>`, never does. The test above passes only
    /// because its temporary folder sits under `/var`, a link, and resolving
    /// it rebuilds both paths with a slash; real logs never matched (#382).
    ///
    /// The paths here are plain on purpose: real logs live under `/Users`
    /// with no link on the way, which is the case that failed, so these
    /// assertions fail without the fix. The linked case is checked below.
    func testLogsFolderMatchesWithOrWithoutTrailingSlash() throws {
        let folder = URL(filePath: "/Users/someone/Library/Logs/com.example", directoryHint: .notDirectory)
        let recorded = URL(filePath: "/Users/someone/Library/Logs/com.example/2026-12-13T20:08:04.989Z.log")

        XCTAssertTrue(DiagnosticExporter.isSameFolder(recorded.deletingLastPathComponent(), folder))
        XCTAssertTrue(DiagnosticExporter.isSameFolder(folder, recorded.deletingLastPathComponent()))
        XCTAssertFalse(DiagnosticExporter.isSameFolder(folder.deletingLastPathComponent(), folder))
        XCTAssertFalse(DiagnosticExporter.isSameFolder(
            URL(filePath: "/Users/someone/Library/Logs/com.example.other/"), folder
        ))
        XCTAssertTrue(DiagnosticExporter.isSameFolder(URL(filePath: "/"), URL(filePath: "/")))

        // A logs folder reached through a link still matches its real folder.
        let real = root.appending(path: "real-logs")
        let link = root.appending(path: "linked-logs", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let linkedLog = real.appending(path: "2026-12-13T20:08:04.989Z.log")
        XCTAssertTrue(DiagnosticExporter.isSameFolder(linkedLog.deletingLastPathComponent(), link))
        XCTAssertTrue(DiagnosticExporter.isSameFolder(link, linkedLog.deletingLastPathComponent()))
    }
}

// MARK: - The log of a diagnosed run

extension DiagnosticReportExportTests {
    private static let openedBottle = URL(filePath: "/tmp/Bottles/A")

    private func openingLog(
        _ opened: URL?, diagnosed: Bool, fallback: URL?, bottleURL: URL? = openedBottle
    ) -> URL? {
        DiagnosticExporter.reportLogFileURL(
            openedWith: opened, diagnosed: diagnosed, fallback: fallback, bottleURL: bottleURL, logsFolder: root
        )
    }

    private func writeLog(_ url: URL, bottle: URL = openedBottle) throws {
        try "Bottle Name: A\nBottle URL: \(bottle.path)\n\nbody".write(to: url, atomically: true, encoding: .utf8)
    }

    /// A report opened from a diagnosis quotes that run's log, and never
    /// another run's once it is gone, because the diagnosis describes it.
    func testDiagnosedRunKeepsItsOwnLogOrNone() throws {
        let opened = root.appending(path: "diagnosed.log")
        let newer = root.appending(path: "newer.log")
        try writeLog(opened)

        XCTAssertEqual(openingLog(opened, diagnosed: true, fallback: newer), opened)
        try FileManager.default.removeItem(at: opened)
        XCTAssertNil(openingLog(opened, diagnosed: true, fallback: newer))
    }

    /// Only a report without a diagnosis falls back to the program's last
    /// log, whether its opening log is gone or was never given. A diagnosed
    /// report quotes no other log, since it could be another run's.
    func testOnlyUndiagnosedReportsFallBack() {
        let opened = root.appending(path: "gone.log")
        let newer = root.appending(path: "newer.log")

        XCTAssertEqual(openingLog(opened, diagnosed: false, fallback: newer), newer)
        XCTAssertEqual(openingLog(nil, diagnosed: false, fallback: newer), newer)
        XCTAssertNil(openingLog(nil, diagnosed: true, fallback: newer))
    }

    /// The log a report is opened with usually comes from the program's
    /// recorded path, which travels with the bottle, so it gets the same
    /// checks: a `.log` in the logs folder that ran in this bottle.
    func testOpeningLogMustBeThisBottlesWhiskyLog() throws {
        let newer = root.appending(path: "newer.log")
        let elsewhere = root.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let outside = elsewhere.appending(path: "outside.log")
        let notALog = root.appending(path: "secret.txt")
        let otherBottle = root.appending(path: "other.log")
        let good = root.appending(path: "good.log")
        try writeLog(outside)
        try writeLog(notALog)
        try writeLog(otherBottle, bottle: URL(filePath: "/tmp/Bottles/B"))
        try writeLog(good)

        for bad in [outside, notALog, otherBottle, root.appending(path: "elsewhere/../elsewhere/outside.log")] {
            XCTAssertNil(openingLog(bad, diagnosed: true, fallback: newer), bad.path)
            XCTAssertEqual(openingLog(bad, diagnosed: false, fallback: newer), newer, bad.path)
        }
        XCTAssertNil(openingLog(good, diagnosed: true, fallback: newer, bottleURL: nil))
        XCTAssertEqual(openingLog(good, diagnosed: true, fallback: newer), good)
    }
}

// MARK: - Names in other forms

extension DiagnosticReportExportTests {
    func testNamesAreScrubbedInTheirJSONEscapedFormToo() {
        let name = #"Game "Deluxe" \ Edition"#
        let json = DiagnosticExporter.dictionaryToJSON(["name": name])
        let scrubbed = DiagnosticExporter.scrub(json, options: ExportOptions(redactedNames: [name]))
        XCTAssertFalse(scrubbed.contains("Deluxe"), scrubbed)
    }

    func testRemediationHistoryLosesRedactedNames() {
        var timeline = RemediationTimeline()
        timeline.record(RemediationTimelineEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            actionId: "set-locale",
            actionTitle: "Set Locale",
            beforeValue: "Secret Game default",
            afterValue: "Secret Game ja_JP"
        ))
        let exported = DiagnosticExporter.exportedTimeline(
            timeline, options: ExportOptions(redactedNames: ["Secret Game"])
        )
        let entry = exported.entries.first
        XCTAssertEqual(entry?.beforeValue, "<redacted> default")
        XCTAssertEqual(entry?.afterValue, "<redacted> ja_JP")
    }

    func testExportsLeaveOutShortNamesTheReporterChose() {
        let scrubbed = DiagnosticExporter.scrub(#"{"name": "HR"}"#, options: ExportOptions(redactedNames: ["HR"]))
        XCTAssertFalse(scrubbed.contains("HR"), scrubbed)
    }

    @MainActor
    func testACancelledExportLeavesNoFile() async {
        let destination = root.appending(path: "Cancelled.zip")
        let task = Task { @MainActor in
            try await DiagnosticExporter.exportZIP(
                diagnosis: nil, bottle: nil, program: nil, logFileURL: nil, timeline: nil, to: destination
            )
        }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get())
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
    }

    func testABottlesNewestLogIsTheNewestThatRanInIt() throws {
        let mine = URL(fileURLWithPath: "/tmp/Bottles/Mine")
        let other = URL(fileURLWithPath: "/tmp/Bottles/Other")
        func log(_ name: String, bottle: URL, age: TimeInterval) throws -> URL {
            let url = root.appending(path: name)
            try "Whisky Version: 3.10.4\nBottle Name: x\nBottle URL: \(bottle.path)\n\nbody".write(
                to: url, atomically: true, encoding: .utf8
            )
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path(percentEncoded: false)
            )
            return url
        }
        _ = try log("old-mine.log", bottle: mine, age: 600)
        let newestMine = try log("new-mine.log", bottle: mine, age: 60)
        _ = try log("newest-other.log", bottle: other, age: 1)

        XCTAssertEqual(
            DiagnosticExporter.newestLog(in: root, forBottleAt: mine)?.lastPathComponent,
            newestMine.lastPathComponent
        )
        XCTAssertNil(DiagnosticExporter.newestLog(in: root, forBottleAt: URL(fileURLWithPath: "/tmp/Bottles/None")))
    }

    @MainActor
    func testCapturesInCrashJSONAndTheReportAreRedacted() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let pattern = CrashPattern(
            id: "dll-load-failure", category: .dependenciesLoading, severity: .error, confidence: 0.9,
            substringPrefilter: nil, regex: "x", tags: [], captureGroups: nil, remediationActionIds: nil
        )
        let capture = home + "Games/Secret/MSVCR100.dll"
        let diagnosis = CrashDiagnosis(
            matches: [DiagnosisMatch(pattern: pattern, lineIndex: 0, lineText: capture, captures: [capture])],
            categoryCounts: [.dependenciesLoading: 1],
            primaryCategory: .dependenciesLoading,
            primaryConfidence: .high,
            headline: nil,
            exitCode: 1,
            applicableRemediationIds: []
        )
        let destination = root.appending(path: "Report.zip")
        try await DiagnosticExporter.exportZIP(
            diagnosis: diagnosis, bottle: nil, program: nil, logFileURL: nil, timeline: nil, to: destination
        )
        let folder = try unpack(destination)
        for name in ["crash.json", "report.md"] {
            let text = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            XCTAssertFalse(text.contains(home), name)
            XCTAssertFalse(text.contains(home.replacingOccurrences(of: "/", with: "\\/")), name)
            XCTAssertTrue(text.contains("MSVCR100.dll"), name)
        }
    }

    func testAProgramsRecordedLogMustBeFromItsOwnBottle() throws {
        let log = root.appending(path: "run.log")
        try "Bottle Name: A\nBottle URL: /tmp/Bottles/A\n\nbody".write(to: log, atomically: true, encoding: .utf8)
        XCTAssertTrue(DiagnosticExporter.logRan(log, inBottleAt: URL(fileURLWithPath: "/tmp/Bottles/A")))
        XCTAssertFalse(DiagnosticExporter.logRan(log, inBottleAt: URL(fileURLWithPath: "/tmp/Bottles/B")))
        XCTAssertFalse(DiagnosticExporter.logRan(root.appending(path: "gone.log"), inBottleAt: root))
    }

    func testLogTextCutInsideACharacterStillDecodes() {
        var data = Data("Bottle Name: Café".utf8)
        data.removeLast() // half of the é
        XCTAssertEqual(DiagnosticExporter.decodeLogText(data, mayBeCut: true), "Bottle Name: Caf")
        // A short read keeps every byte, so a Latin-1 log's last letter survives.
        XCTAssertEqual(DiagnosticExporter.decodeLogText(Data([0x43, 0x61, 0x66, 0xE9]), mayBeCut: false), "Café")
    }
}
