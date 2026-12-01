//
//  SystemInfoTests.swift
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

import SemanticVersion
@testable import WhiskyKit
import XCTest

final class SystemInfoTests: XCTestCase {
    private let notesURL = URL(string: "https://github.com/frankea/Whisky/releases/tag/v4.8.10-beta.1")

    private func sample(engine: String? = "4.8.7", beta: Bool = false, gpu: String? = "Apple M3 Pro") -> SystemInfo {
        SystemInfo(
            appVersion: "3.10.4",
            appBuild: "52",
            engineVersion: engine,
            engineIsBeta: beta,
            dxvkVersion: "1.10.3",
            dxmtVersion: nil,
            macOSVersion: "15.2.0",
            isAppleSilicon: true,
            macModel: "Mac15,6",
            chip: "Apple M3 Pro",
            memoryGB: 18,
            gpu: gpu
        )
    }

    // MARK: - Engine version

    func testNoEngineMeansNoVersionEvenWithABetaRecordLeftOver() throws {
        let record = try InstalledBetaRecord(tag: "v4.8.10-beta.1", notesURL: XCTUnwrap(notesURL))
        XCTAssertNil(SystemInfo.engineVersionString(installed: nil, beta: record))
    }

    func testStableEngineReportsMajorMinorPatch() {
        XCTAssertEqual(SystemInfo.engineVersionString(installed: SemanticVersion(4, 8, 7), beta: nil), "4.8.7")
    }

    func testBetaEngineReportsItsFullTagNotTheStampedVersion() throws {
        // A beta's plist stamps the version it is a candidate for.
        let record = try InstalledBetaRecord(tag: "v4.8.10-beta.1", notesURL: XCTUnwrap(notesURL))
        XCTAssertEqual(
            SystemInfo.engineVersionString(installed: SemanticVersion(4, 8, 10), beta: record),
            "4.8.10-beta.1"
        )
    }

    func testBetaTagThatIsNotAVersionIsReportedAsWritten() throws {
        let record = try InstalledBetaRecord(tag: "vnext", notesURL: XCTUnwrap(notesURL))
        XCTAssertEqual(SystemInfo.engineVersionString(installed: SemanticVersion(4, 8, 10), beta: record), "next")
    }

    // MARK: - Hardware

    func testMemoryRoundsToWholeGigabytes() {
        XCTAssertEqual(SystemInfo.gigabytes(17_179_869_184), 16)
        XCTAssertEqual(SystemInfo.gigabytes(19_327_352_832), 18)
        XCTAssertEqual(SystemInfo.gigabytes(8_500_000_000), 8)
    }

    func testSysctlReadsAStringAndRejectsAnUnknownName() {
        XCTAssertNotNil(SystemInfo.sysctlString("hw.model"))
        XCTAssertNil(SystemInfo.sysctlString("whisky.no.such.name"))
    }

    func testCurrentDescribesThisMac() {
        let info = SystemInfo.current()
        XCTAssertEqual(info.macOSVersion, MacOSVersion.current.description)
        XCTAssertEqual(info.isAppleSilicon, HostArchitecture.isAppleSilicon)
        XCTAssertGreaterThan(info.memoryGB, 0)
        XCTAssertNotNil(info.macModel)
        XCTAssertNotNil(info.chip)
    }

    // MARK: - Formatting

    func testDescriptions() {
        XCTAssertEqual(sample().appVersionDescription, "3.10.4 (52)")
        XCTAssertEqual(sample().engineDescription, "4.8.7")
        XCTAssertEqual(sample(engine: "4.8.10-beta.1", beta: true).engineDescription, "4.8.10-beta.1 (beta)")
        XCTAssertEqual(sample(engine: nil).engineDescription, "not installed")
        XCTAssertEqual(sample().macDescription, "Mac15,6, Apple M3 Pro, 18 GB")

        var noApp = sample()
        noApp.appVersion = ""
        XCTAssertEqual(noApp.appVersionDescription, "unknown")
    }

    func testMarkdownListLeavesOutUnknownsAndAGPUThatIsTheChip() {
        let list = sample().markdownList
        XCTAssertTrue(list.hasPrefix("- **Whisky:** 3.10.4 (52)\n- **Engine:** 4.8.7\n"))
        XCTAssertTrue(list.contains("- **DXVK:** 1.10.3\n"))
        XCTAssertFalse(list.contains("DXMT"))
        XCTAssertTrue(list.contains("- **Mac:** Mac15,6\n- **Chip:** Apple M3 Pro\n- **Memory:** 18 GB\n"))
        XCTAssertFalse(list.contains("GPU"))

        XCTAssertTrue(sample(gpu: "AMD Radeon Pro 5500M").markdownList.contains("- **GPU:** AMD Radeon Pro 5500M\n"))
    }

    func testDictionaryCarriesTheEngineAndHardware() {
        let info = sample(engine: "4.8.10-beta.1", beta: true).dictionary
        XCTAssertEqual(info["whiskyWineVersion"], "4.8.10-beta.1")
        XCTAssertEqual(info["engineIsBeta"], "true")
        XCTAssertEqual(info["macModel"], "Mac15,6")
        XCTAssertEqual(info["chip"], "Apple M3 Pro")
        XCTAssertEqual(info["memoryGB"], "18")
        XCTAssertNil(info["dxmtVersion"])
        XCTAssertNil(sample(engine: nil).dictionary["engineIsBeta"])
    }

    // MARK: - Reports use it

    func testDiagnosticSystemJSONComesFromSystemInfo() async {
        let json = await DiagnosticExporter.generateSystemInfoJSON()
        XCTAssertTrue(json.contains("\"memoryGB\""))
        XCTAssertTrue(json.contains("\"macOS\": \"\(MacOSVersion.current.description)\""))
    }

    func testBetaResultLineNamesTheBetaTheMacAndTheResult() {
        let line = BetaFeedback.resultLine(tag: "v4.8.10-beta.1", system: sample(), fixed: true)
        XCTAssertEqual(line, "Beta v4.8.10-beta.1: fixed. Mac15,6, Apple M3 Pro, macOS 15.2.0, Whisky 3.10.4 (52)")
        XCTAssertTrue(
            BetaFeedback.resultLine(tag: "v4.8.10-beta.1", system: sample(), fixed: false)
                .hasPrefix("Beta v4.8.10-beta.1: still broken. ")
        )
    }
}
