//
//  ProblemReportTests.swift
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

@testable import WhiskyKit
import XCTest

final class ProblemReportTests: XCTestCase {
    private var root = URL(filePath: "/dev/null")

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appending(path: "ProblemReportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private let system = SystemInfo(
        appVersion: "3.10.4", appBuild: "52", engineVersion: "4.8.10-beta.1", engineIsBeta: true,
        dxvkVersion: nil, dxmtVersion: nil, macOSVersion: "15.6.0", isAppleSilicon: true,
        macModel: "Mac15,6", chip: "Apple M3 Pro", memoryGB: 18, gpu: nil
    )

    private var diagnosis: CrashDiagnosis {
        let pattern = CrashPattern(
            id: "dll-load-failure", category: .dependenciesLoading, severity: .error, confidence: 0.9,
            substringPrefilter: nil, regex: "x", tags: [], captureGroups: nil, remediationActionIds: nil
        )
        return CrashDiagnosis(
            matches: [DiagnosisMatch(pattern: pattern, lineIndex: 0, lineText: "x", captures: [])],
            categoryCounts: [.dependenciesLoading: 1],
            primaryCategory: .dependenciesLoading,
            primaryConfidence: .high,
            headline: "Missing DLL",
            exitCode: 1,
            applicableRemediationIds: []
        )
    }

    @MainActor
    private func makeProgram(bottleName: String) throws -> (Bottle, Program) {
        let bottleURL = root.appending(path: "Bottle")
        let programURL = bottleURL.appending(path: "drive_c/Games/Blackwater.exe")
        try FileManager.default.createDirectory(
            at: programURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("exe".utf8).write(to: programURL)
        let bottle = Bottle(bottleUrl: bottleURL)
        bottle.settings.name = bottleName
        return (bottle, Program(url: programURL, bottle: bottle))
    }

    // MARK: - Title

    func testTitleIsTheFirstLineOfWhatHappened() {
        XCTAssertEqual(ProblemReport.title(whatHappened: "  Black   screen\nthen a crash", prefix: nil), "Black screen")
        XCTAssertEqual(
            ProblemReport.title(whatHappened: "Black screen", prefix: "[v4.8.10-beta.1]"),
            "[v4.8.10-beta.1] Black screen"
        )
        XCTAssertEqual(ProblemReport.title(whatHappened: "", prefix: "[beta]"), "[beta]")
        let long = ProblemReport.title(whatHappened: String(repeating: "a", count: 200), prefix: nil)
        XCTAssertEqual(long.count, 80)
        XCTAssertTrue(long.hasSuffix("\u{2026}"))
    }

    // MARK: - Report without a bottle

    @MainActor
    func testReportWithNothingPickedCarriesTheSystemAndTheMarker() {
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "Whisky froze", steps: "Open Settings"),
            system: system,
            logTail: nil
        )
        XCTAssertEqual(report.draft.title, "Whisky froze")
        XCTAssertNil(report.draft.settings)
        XCTAssertEqual(report.draft.engineVersion, "4.8.10-beta.1")
        XCTAssertEqual(report.draft.marker, "<!-- whisky-report v1 engine=4.8.10-beta.1 pattern=none -->")
        XCTAssertTrue(report.draft.systemInfo.contains("- **Chip:** Apple M3 Pro"))
        XCTAssertTrue(report.fullText.contains("### Steps to reproduce\n\nOpen Settings"))
        XCTAssertFalse(report.fullText.contains("### Wine log"))
        XCTAssertLessThanOrEqual(report.link.url.absoluteString.utf8.count, IssueURLBuilder.maxURLLength)
    }

    // MARK: - Report for a program

    @MainActor
    func testReportForAProgramCarriesItsSettingsDiagnosisAndLog() throws {
        let (bottle, program) = try makeProgram(bottleName: "Steam Games")
        let report = ProblemReport(
            request: ProblemReportRequest(
                whatHappened: "Blackwater crashes", bottle: bottle, program: program, diagnosis: diagnosis
            ),
            system: system,
            logTail: "err:module:import_dll Library d3dx9_43.dll not found\nwine: Unhandled exception"
        )
        let settings = try XCTUnwrap(report.draft.settings)
        XCTAssertTrue(settings.contains("**Bottle:** Steam Games"))
        XCTAssertTrue(settings.contains("**Program:** Blackwater.exe"))
        XCTAssertTrue(settings.contains("- Runs on: "))
        XCTAssertTrue(settings.contains("- Graphics backend: recommended"))
        XCTAssertTrue(report.draft.marker.contains("pattern=dll-load-failure"))
        XCTAssertTrue(report.draft.diagnosis?.contains("- Missing DLL") ?? false)
        XCTAssertTrue(report.fullText.contains("```\nerr:module:import_dll"))
        XCTAssertTrue(report.redactedNames.isEmpty)
    }

    @MainActor
    func testLeavingNamesOutRemovesThemEverywhere() throws {
        let (bottle, program) = try makeProgram(bottleName: "Steam Games")
        let report = ProblemReport(
            request: ProblemReportRequest(
                whatHappened: "Blackwater crashes in Steam Games",
                bottle: bottle,
                program: program,
                includeNames: false
            ),
            system: system,
            logTail: "Z:\\Bottles\\Steam Games\\drive_c\\Games\\Blackwater.exe: crashed"
        )
        for text in [report.fullText, report.link.previewText, report.draft.title] {
            XCTAssertFalse(text.contains("Steam Games"), text)
            XCTAssertFalse(text.contains("Blackwater"), text)
        }
        XCTAssertTrue(report.draft.settings?.contains("(name not included)") ?? false)
        XCTAssertEqual(Set(report.redactedNames), ["Steam Games", "Blackwater.exe", "Blackwater"])
    }

    @MainActor
    func testLeavingNamesOutCoversTheBottleTheQuotedLogNames() throws {
        // With no program picked the newest log is quoted, and it can be another bottle's.
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "It froze", includeNames: false),
            system: system,
            logTail: "Whisky Version: 3.10.4\nBottle Name: QA Locale UI\nBottle URL: /tmp/x\nQA Locale UI started"
        )
        XCTAssertFalse(report.fullText.contains("QA Locale UI"), report.fullText)
        XCTAssertFalse(report.link.previewText.contains("QA Locale UI"))
        XCTAssertEqual(report.redactedNames, ["QA Locale UI"])
        XCTAssertEqual(ProblemReport.headerNames(inLog: "Bottle Name: A b\nBottle Name:  \nother"), ["A b"])
    }

    @MainActor
    func testReportTextIsRedacted() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "It failed with token=abc123secret in \(home)Games"),
            system: system,
            logTail: "C:\\users\\someone\\AppData password=hunter22"
        )
        XCTAssertFalse(report.fullText.contains("abc123secret"))
        XCTAssertFalse(report.fullText.contains("hunter22"))
        XCTAssertFalse(report.fullText.contains("someone"))
        XCTAssertFalse(report.fullText.contains(home))
        for name in Redactor.machineIdentities {
            XCTAssertFalse(report.fullText.localizedCaseInsensitiveContains(name))
        }
    }

    @MainActor
    func testContextFromTroubleshootingRidesWithTheSettings() {
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "Still broken", context: "Tried: switch to DXVK (failed)"),
            system: system,
            logTail: nil
        )
        XCTAssertEqual(report.draft.settings, "**Context:**\nTried: switch to DXVK (failed)")
    }

    func testLogTailIsReadFromTheEnd() async throws {
        let log = root.appending(path: "run.log")
        let lines = (0 ..< 400).map { "line \($0)" }.joined(separator: "\n")
        try lines.write(to: log, atomically: true, encoding: .utf8)
        let read = await ProblemReport.readLogTail(log)
        let tail = try XCTUnwrap(read)
        XCTAssertTrue(tail.hasSuffix("line 399"))
        XCTAssertEqual(tail.split(separator: "\n").count, ProblemReport.logLineCount)
        let missing = await ProblemReport.readLogTail(root.appending(path: "gone.log"))
        XCTAssertNil(missing)
        let none = await ProblemReport.readLogTail(nil)
        XCTAssertNil(none)
    }

    @MainActor
    func testTheLogHeaderNamesTheBottleEvenWhenTheTailDoesNot() {
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "It froze", includeNames: false),
            system: system,
            logTail: "late line from Long Bottle Name run",
            logHeader: "Whisky Version: 3.10.4\nBottle Name: Long Bottle Name\n"
        )
        XCTAssertEqual(report.redactedNames, ["Long Bottle Name"])
        XCTAssertFalse(report.fullText.contains("Long Bottle Name"))
    }

    func testLogHeaderIsReadFromTheStart() async throws {
        let log = root.appending(path: "long.log")
        let body = (0 ..< 2_000).map { "line \($0)" }.joined(separator: "\n")
        try ("Bottle Name: First\n" + body).write(to: log, atomically: true, encoding: .utf8)
        let header = await ProblemReport.readLogHeader(log)
        XCTAssertTrue(header?.hasPrefix("Bottle Name: First\n") ?? false)
        XCTAssertLessThanOrEqual(header?.utf8.count ?? 0, 8 * 1_024)
    }

    func testTheArgumentsLineGivesAwayTheProgramAndItsFolders() {
        let unix = "Arguments: start /unix /Users/x/Bottles/B/drive_c/"
            + "Program Files (x86)/Secret Studio/Hidden Game.exe -k"
        XCTAssertEqual(
            Set(ProblemReport.headerNames(inLog: unix)),
            ["Hidden Game.exe", "Hidden Game", "Secret Studio"]
        )
        let windows = #"Arguments: C:\Games\Quiet\run.bat"#
        XCTAssertEqual(
            Set(ProblemReport.programNames(inArguments: String(windows.dropFirst(11)))),
            ["run.bat", "run", "Games", "Quiet"]
        )
    }

    @MainActor
    func testLeavingNamesOutCoversTheProgramTheQuotedLogRan() {
        let header = "Bottle Name: B\nBottle URL: /tmp/B\n\n"
            + "Arguments: start /unix /tmp/B/drive_c/Games/Hidden Game.exe\n"
        let report = ProblemReport(
            request: ProblemReportRequest(whatHappened: "It froze", includeNames: false),
            system: system,
            logTail: "err: Hidden Game.exe crashed",
            logHeader: header
        )
        XCTAssertFalse(report.fullText.contains("Hidden Game"), report.fullText)
    }
}
