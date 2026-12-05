//
//  ProblemReportLogTailTests.swift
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

final class ProblemReportLogTailTests: XCTestCase {
    private var root = URL(filePath: "/dev/null")

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appending(path: "ProblemReportLogTailTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// MoltenVK's start-up report, as each Wine process that starts Vulkan
    /// prints it.
    private func moltenVKReport(extensions: Int = 154) -> [String] {
        [
            "[mvk-info] MoltenVK version 1.4.2, supporting Vulkan version 1.4.357.",
            "\tThe following \(extensions) Vulkan extensions are supported:"
        ]
            + (0 ..< extensions).map { "\tVK_KHR_extension_\($0) v1" }
            + [
                "[mvk-info] GPU device:",
                "\tmodel: Apple M5 Max",
                "\tsupports the following GPU Features:",
                "\t\tGPU Family Metal 4"
            ]
    }

    func testMoltenVKDetailsAreLeftOutAndTheHeadingsKept() {
        let log = (["0024:err:module:import_dll Library SDL2.dll not found"] + moltenVKReport()
            + ["0024:fixme:dxgi:DXGIGetDebugInterface1 stub", "wine: Unhandled page fault"])
            .joined(separator: "\n")
        let condensed = ProblemReport.omittingMoltenVKDetails(log)
        XCTAssertEqual(condensed.split(separator: "\n").map(String.init), [
            "0024:err:module:import_dll Library SDL2.dll not found",
            "[mvk-info] MoltenVK version 1.4.2, supporting Vulkan version 1.4.357.",
            "\t(155 lines of MoltenVK details left out)",
            "[mvk-info] GPU device:",
            "\t(3 lines of MoltenVK details left out)",
            "0024:fixme:dxgi:DXGIGetDebugInterface1 stub",
            "wine: Unhandled page fault"
        ])
    }

    func testMoltenVKWarningsAndOtherIndentedLinesStay() {
        let log = [
            "[mvk-warn] VK_ERROR_FEATURE_NOT_PRESENT: vkCreateDevice(): Metal does not support this feature.",
            "\tdetail kept",
            "Backtrace:",
            "\t=>0 0x7bd2c0a1 in game (+0x1234)",
            "[mvk-info] Created VkDevice",
            "\tqueue family 0",
            ""
        ].joined(separator: "\n")
        XCTAssertEqual(ProblemReport.omittingMoltenVKDetails(log).split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init), [
            "[mvk-warn] VK_ERROR_FEATURE_NOT_PRESENT: vkCreateDevice(): Metal does not support this feature.",
            "\tdetail kept",
            "Backtrace:",
            "\t=>0 0x7bd2c0a1 in game (+0x1234)",
            "[mvk-info] Created VkDevice",
            "\t(1 line of MoltenVK details left out)",
            ""
        ])
    }

    func testTheQuotedTailReachesPastMoltenVKReports() async throws {
        // Three processes' worth of MoltenVK reports after the run's own lines
        // would push all of them out of a plain 150-line tail.
        let run = (0 ..< 60).map { "0024:err:run: line \($0)" }
        let lines = run + moltenVKReport() + moltenVKReport() + moltenVKReport() + ["wine: Unhandled page fault"]
        let log = root.appending(path: "run.log")
        try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        let read = await ProblemReport.readLogTail(log)
        let tail = try XCTUnwrap(read)
        XCTAssertTrue(tail.contains("0024:err:run: line 0"))
        XCTAssertTrue(tail.hasSuffix("wine: Unhandled page fault"))
        XCTAssertFalse(tail.contains("VK_KHR_extension_"))
        XCTAssertLessThanOrEqual(tail.split(separator: "\n").count, ProblemReport.logLineCount)
    }
}
