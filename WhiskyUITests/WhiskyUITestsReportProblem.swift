//
//  WhiskyUITestsReportProblem.swift
//  WhiskyUITests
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

import AppKit
import XCTest

final class WhiskyUITestsReportProblem: WhiskyUITestCase {
    /// Opens Help > Report a Problem… and returns the What happened? field.
    @discardableResult
    func openReportSheet() -> XCUIElement {
        app.menuBars.menuBarItems["Help"].click()
        require(app.menuItems["Report a Problem…"], "Report a Problem menu item").click()
        return require(app.textViews["report.whatHappened"], "What happened? field")
    }

    /// Returns the link preview's text once it shows `expected`.
    func previewText(containing expected: String) -> String {
        // Selectable text can come through as a text view rather than a static
        // text, with its content in the value, so match any element by id.
        let query = app.descendants(matching: .any).matching(identifier: "report.preview")
        require(query.firstMatch, "link preview")
        // Polled with a fresh lookup each time: a predicate wait can keep
        // reading a cached snapshot taken before the report was rebuilt.
        var text = ""
        let deadline = Date().addingTimeInterval(10)
        repeat {
            // On some macOS versions the long selectable text is split over
            // several elements that share the identifier.
            text = query.allElementsBoundByIndex.map(Self.text(of:)).joined(separator: "\n")
            if text.contains(expected) {
                return text
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        XCTFail("preview never showed \(expected); it shows: \(text.prefix(200))")
        return text
    }

    /// An element's text, whether it reports it as its label or its value.
    static func text(of element: XCUIElement) -> String {
        let value = element.value as? String ?? ""
        return value.count > element.label.count ? value : element.label
    }

    /// Names that identify the Mac running the test.
    var identifyingNames: [String] {
        [NSUserName(), NSFullUserName(), Host.current().localizedName ?? ""]
            .filter { $0.count >= 3 }
    }

    /// A description that shares no text with this Mac's names, so redaction
    /// can't change it and it can't make the name checks below fail.
    var safeDescription: String {
        let candidates = ["Black window after launch, check 7Q4Z", "Crash on start, check 9X2K", "Q7Z4 X9K2"]
        return candidates.first { candidate in
            !identifyingNames.contains { candidate.localizedCaseInsensitiveContains($0) }
        } ?? "Q7Z4"
    }

    func testReportSheetBuildsARedactedReportAndCopiesIt() {
        let description = safeDescription
        let field = openReportSheet()
        field.click()
        field.typeText(description)

        let preview = previewText(containing: description)
        XCTAssertTrue(preview.contains("whisky-report v1"))
        for name in identifyingNames {
            XCTAssertFalse(preview.localizedCaseInsensitiveContains(name), "preview shows \(name)")
        }

        let copy = app.buttons["Copy Report"]
        XCTAssertTrue(UIWait.until(NSPredicate(format: "isEnabled == true"), object: copy))
        copy.click()
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(copied.contains("### Description\n\n\(description)"))
        XCTAssertTrue(copied.contains("<!-- whisky-report v1 "))

        app.buttons["Cancel"].click()
        XCTAssertFalse(app.textViews["report.whatHappened"].waitForExistence(timeout: 1))
    }

    func testOpenOnGitHubWaitsForADescription() {
        openReportSheet()
        let open = require(app.buttons["Open on GitHub"], "Open on GitHub button")
        XCTAssertFalse(open.isEnabled, "a report with nothing in What happened? can't be opened")
        app.buttons["Cancel"].click()
    }
}

/// Waiting on a predicate without failing the test on a miss.
enum UIWait {
    static func until(_ predicate: NSPredicate, object: Any, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: object)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
