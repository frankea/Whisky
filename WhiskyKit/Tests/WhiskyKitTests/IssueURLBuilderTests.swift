//
//  IssueURLBuilderTests.swift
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

final class IssueURLBuilderTests: XCTestCase {
    private func draft(
        description: String = "The game shows a black window.",
        steps: String = "1. Launch it",
        settings: String? = "**Bottle:** Games",
        diagnosis: String? = "**Crash diagnosis**\n- Exit code: 1",
        logTail: String? = "line 1\nline 2"
    ) -> IssueDraft {
        IssueDraft(
            title: "The game shows a black window.",
            description: description,
            steps: steps,
            whiskyVersion: "3.10.4 (52)",
            engineVersion: "4.8.10-beta.1",
            macOSOption: "Sequoia (macOS 15.5+)",
            graphicsBackendOption: "DXMT",
            marker: IssueURLBuilder.marker(engine: "4.8.10-beta.1", patternID: "dll-load-failure"),
            systemInfo: "**System**\n- **macOS:** 15.6.0",
            settings: settings,
            diagnosis: diagnosis,
            logTail: logTail
        )
    }

    private func value(_ id: String, in link: IssueLink) -> String? {
        link.fields.first { $0.id == id }?.value
    }

    private func queryValue(_ id: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == id }?.value
    }

    // MARK: - A report that fits

    func testSmallReportIsCarriedWhole() {
        let link = IssueURLBuilder.link(for: draft())
        XCTAssertFalse(link.wasTrimmed)
        XCTAssertTrue(link.url.absoluteString
            .hasPrefix("https://github.com/frankea/Whisky/issues/new?template=bug.yml&"))
        XCTAssertEqual(queryValue("description", in: link.url), "The game shows a black window.")
        XCTAssertEqual(queryValue("reproduce", in: link.url), "1. Launch it")
        XCTAssertEqual(queryValue("wine-version", in: link.url), "4.8.10-beta.1")
        XCTAssertEqual(queryValue("mac-version", in: link.url), "Sequoia (macOS 15.5+)")
        XCTAssertEqual(queryValue("logs", in: link.url), "line 1\nline 2")
        let diagnostics = queryValue("diagnostics", in: link.url) ?? ""
        XCTAssertTrue(diagnostics
            .hasPrefix("<!-- whisky-report v1 engine=4.8.10-beta.1 pattern=dll-load-failure -->\n\n"))
        XCTAssertTrue(diagnostics.contains("**Bottle:** Games"))
        XCTAssertTrue(diagnostics.contains("Exit code: 1"))
    }

    func testEmptyFieldsAreLeftOut() {
        let link = IssueURLBuilder.link(for: draft(steps: "", settings: nil, diagnosis: nil, logTail: nil))
        XCTAssertNil(value("reproduce", in: link))
        XCTAssertNil(value("logs", in: link))
        XCTAssertFalse(link.url.absoluteString.contains("reproduce="))
    }

    func testReservedCharactersAreEncodedSoTheyCannotSplitTheQuery() {
        let text = "a&title=b+c=d #e%f/?\n"
        XCTAssertEqual(IssueURLBuilder.percentEncode(text), "a%26title%3Db%2Bc%3Dd%20%23e%25f%2F%3F%0A")
        let link = IssueURLBuilder.link(for: draft(description: text))
        XCTAssertEqual(queryValue("description", in: link.url), text)
        XCTAssertEqual(queryValue("title", in: link.url), "The game shows a black window.")
    }

    // MARK: - The byte budget

    func testHugeLogKeepsItsNewestLinesWithinTheBudget() throws {
        let log = (0 ..< 10_000).map { "0024:err:module:import_dll line \($0)" }.joined(separator: "\n")
        let link = IssueURLBuilder.link(for: draft(logTail: log))

        XCTAssertTrue(link.wasTrimmed)
        XCTAssertLessThanOrEqual(link.url.absoluteString.utf8.count, IssueURLBuilder.maxURLLength)
        let logs = try XCTUnwrap(value("logs", in: link))
        XCTAssertTrue(logs.hasPrefix(IssueURLBuilder.trimmedLogNote + "\n"))
        XCTAssertTrue(logs.hasSuffix("line 9999"))
        XCTAssertFalse(logs.contains("line 0\n"))
        // Higher-priority sections are untouched.
        XCTAssertEqual(value("description", in: link), "The game shows a black window.")
        XCTAssertTrue(value("diagnostics", in: link)?.contains("Exit code: 1") ?? false)
    }

    func testBudgetIsNeverExceededWhateverIsHuge() {
        let cjk = String(repeating: "游戏启动后黑屏，", count: 2_000)
        let emoji = String(repeating: "🍷👨‍👩‍👧", count: 2_000)
        let ascii = String(repeating: "x", count: 50_000)
        let drafts = [
            draft(description: cjk),
            draft(steps: emoji),
            draft(settings: ascii, diagnosis: cjk, logTail: emoji),
            draft(description: cjk, steps: cjk, settings: cjk, diagnosis: cjk, logTail: cjk)
        ]
        for draft in drafts {
            let link = IssueURLBuilder.link(for: draft)
            XCTAssertLessThanOrEqual(link.url.absoluteString.utf8.count, IssueURLBuilder.maxURLLength)
            XCTAssertNotNil(URLComponents(url: link.url, resolvingAgainstBaseURL: false)?.queryItems)
        }
    }

    func testLowerPrioritySectionsGoBeforeTheReportersOwnText() {
        let big = String(repeating: "settings line\n", count: 1_000)
        let link = IssueURLBuilder.link(for: draft(settings: big, logTail: big))
        XCTAssertNil(value("logs", in: link))
        let diagnostics = value("diagnostics", in: link) ?? ""
        XCTAssertFalse(diagnostics.contains("settings line"))
        XCTAssertTrue(diagnostics.contains("**System**"), "system info outranks the settings")
        XCTAssertEqual(value("description", in: link), "The game shows a black window.")
        XCTAssertEqual(value("reproduce", in: link), "1. Launch it")
    }

    func testLongNonASCIIDescriptionIsCutOnACharacterBoundary() throws {
        let text = String(repeating: "黑屏🍷", count: 3_000)
        let link = IssueURLBuilder.link(for: draft(description: text, logTail: nil))
        let description = try XCTUnwrap(value("description", in: link))
        XCTAssertTrue(description.hasSuffix("\u{2026}"))
        XCTAssertTrue(text.hasPrefix(String(description.dropLast())))
        XCTAssertGreaterThan(description.count, 100)
        XCTAssertLessThanOrEqual(link.url.absoluteString.utf8.count, IssueURLBuilder.maxURLLength)
        XCTAssertNil(value("diagnostics", in: link)?.range(of: "Exit code"))
    }

    func testTheLinkIsAsLongAsTheLengthItWasFittedTo() {
        let state = IssueURLBuilder.FitState(draft: draft())
        XCTAssertEqual(
            IssueURLBuilder.length(of: state),
            IssueURLBuilder.url(for: state.fields).absoluteString.utf8.count
        )
    }

    // MARK: - Marker and options

    func testMarkerValuesCannotBreakTheComment() {
        XCTAssertEqual(
            IssueURLBuilder.marker(engine: nil, patternID: nil),
            "<!-- whisky-report v1 engine=none pattern=none -->"
        )
        XCTAssertEqual(
            IssueURLBuilder.marker(engine: "4.8 -->x", patternID: "a--b\nc"),
            "<!-- whisky-report v1 engine=4.8x pattern=a-bc -->"
        )
    }

    func testMacOSOptions() {
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 15, minor: 0), "Sequoia (macOS 15.0)")
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 15, minor: 4), "Sequoia (macOS 15.4)")
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 15, minor: 7), "Sequoia (macOS 15.5+)")
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 26, minor: 2), "Tahoe (macOS 26)")
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 27, minor: 0), "macOS 27")
        XCTAssertEqual(IssueURLBuilder.macOSOption(major: 28, minor: 0), "Other (specify in description)")
    }

    // MARK: - The form itself

    /// `.github/ISSUE_TEMPLATE/bug.yml`, found from this file's location.
    private static let bugTemplateURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // WhiskyKitTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // WhiskyKit
        .deletingLastPathComponent() // repository root
        .appending(path: ".github/ISSUE_TEMPLATE/bug.yml")

    func testEveryFieldAndOptionTheLinkFillsExistsInTheForm() throws {
        let template = try String(contentsOf: Self.bugTemplateURL, encoding: .utf8)
        for id in IssueURLBuilder.fieldIDs where id != "title" {
            XCTAssertTrue(template.contains("id: \(id)\n"), "bug.yml has no field \(id)")
        }
        var options = Set<String>()
        for major in [15, 26, 27, 28] {
            for minor in 0 ... 7 {
                options.insert(IssueURLBuilder.macOSOption(major: major, minor: minor))
            }
        }
        options.formUnion(GraphicsBackend.allCases.map(IssueURLBuilder.graphicsBackendOption))
        for option in options {
            XCTAssertTrue(template.contains("- \"\(option)\"\n"), "bug.yml has no option \(option)")
        }
    }
}
