//
//  CrashClassifierHelperProcessTests.swift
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

@testable import WhiskyKit
import XCTest

final class CrashClassifierHelperProcessTests: XCTestCase {
    func testSteamGLDriverQueryImportFailureIsNotACrash() {
        // Steam runs gldriverquery.exe on every launch, it can't find SDL2.dll,
        // and Steam carries on; matching it put a crash banner on every
        // Steam launch and offered .NET and VC++ installs (#434)
        let classifier = CrashClassifier()
        let log = """
        0954:err:module:import_dll Library SDL2.dll (which is needed by \
        L"C:\\\\Program Files (x86)\\\\Steam\\\\bin\\\\gldriverquery.exe") not found
        0954:err:module:loader_init Importing dlls for \
        L"C:\\\\Program Files (x86)\\\\Steam\\\\bin\\\\gldriverquery.exe" failed, status c0000135
        0960:err:module:import_dll Library SDL2.dll (which is needed by \
        L"C:\\\\Program Files (x86)\\\\Steam\\\\bin\\\\gldriverquery64.exe") not found
        """
        let diagnosis = classifier.classify(log: log, exitCode: 0)
        XCTAssertFalse(diagnosis.matches.contains { $0.pattern.id == "dll-load-failure" })

        let game = classifier.classify(
            log: #"0024:err:module:import_dll Library SDL2.dll (which is needed by L"C:\\Games\\game.exe") not found"#
        )
        XCTAssertEqual(game.matches.first { $0.pattern.id == "dll-load-failure" }?.captures.first, "SDL2.dll")

        // only the helper's own basename is skipped
        let lookalike = classifier.classify(
            log: #"0024:err:module:import_dll Library SDL2.dll (which is needed by "#
                + #"L"C:\\Games\\mygldriverquery.exe") not found"#
        )
        XCTAssertTrue(lookalike.matches.contains { $0.pattern.id == "dll-load-failure" })
        let bare = classifier.classify(
            log: #"0024:err:module:import_dll Library SDL2.dll (which is needed by L"gldriverquery.exe") not found"#
        )
        XCTAssertFalse(bare.matches.contains { $0.pattern.id == "dll-load-failure" })
    }
}
