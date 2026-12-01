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

    /// Expands the link preview and returns its text once it shows `expected`.
    func previewText(containing expected: String) -> String {
        let disclosure = app.descendants(matching: .disclosureTriangle)
            .matching(NSPredicate(format: "label CONTAINS 'goes into the link'"))
            .firstMatch
        if disclosure.waitForExistence(timeout: 5), (disclosure.value as? Int) != 1 {
            disclosure.click()
        }
        let preview = require(app.staticTexts["report.preview"], "link preview")
        let shown = NSPredicate(format: "label CONTAINS %@", expected)
        let result = UIWait.until(shown, object: preview)
        XCTAssertTrue(result, "preview never showed \(expected)")
        return preview.label
    }

    /// Names that identify the Mac running the test.
    var identifyingNames: [String] {
        [NSUserName(), NSFullUserName(), Host.current().localizedName ?? ""]
            .filter { $0.count >= 3 }
    }

    func testReportSheetBuildsARedactedReportAndCopiesIt() {
        let field = openReportSheet()
        field.click()
        field.typeText("UI test: the game shows a black window")

        let preview = previewText(containing: "UI test: the game shows a black window")
        XCTAssertTrue(preview.contains("whisky-report v1"))
        for name in identifyingNames {
            XCTAssertFalse(preview.localizedCaseInsensitiveContains(name), "preview shows \(name)")
        }

        let copy = app.buttons["Copy Report"]
        XCTAssertTrue(UIWait.until(NSPredicate(format: "isEnabled == true"), object: copy))
        copy.click()
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(copied.contains("### Description\n\nUI test: the game shows a black window"))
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
