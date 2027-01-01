//
//  ProgramArgumentSeparatorTests.swift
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
import Testing
@testable import WhiskyKit

/// `whisky run` hands the words after the path to the program. These cases check that
/// they reach ArgumentParser behind a `--`, where it can't read them as run's own flags.
@Suite("Program argument separator")
struct ProgramArgumentSeparatorTests {
    private let ownFlags: Set<String> = ["-c", "--command", "--follow", "--tail-log", "-h", "--help"]

    private func separate(_ arguments: [String]) -> [String] {
        ProgramArgumentSeparator.separate(arguments, subcommand: "run", positionalCount: 2, ownFlags: ownFlags)
    }

    @Test(
        "Single-dash program options go behind --",
        arguments: [["-applaunch", "730"], ["-cef-disable-gpu"], ["-windowed"], ["/S"], ["--disable-gpu"]]
    )
    func programOptions(_ program: [String]) {
        #expect(separate(["run", "Steam", "steam.exe"] + program)
            == ["run", "Steam", "steam.exe", "--"] + program)
    }

    @Test("Run's own flags stay in front wherever they were written")
    func ownFlagsStay() {
        #expect(separate(["run", "-c", "Steam", "steam.exe", "-applaunch", "--follow", "730", "--tail-log"])
            == ["run", "-c", "Steam", "steam.exe", "--follow", "--tail-log", "--", "-applaunch", "730"])
    }

    @Test("Words after the user's -- are the program's, a later -- included")
    func userTerminator() {
        #expect(separate(["run", "B", "app.exe", "-x", "--", "--follow", "--", "-c"])
            == ["run", "B", "app.exe", "--", "-x", "--follow", "--", "-c"])
    }

    @Test("A command line with no program arguments is unchanged")
    func noProgramArguments() {
        #expect(separate(["run", "B", "app.exe", "--follow"]) == ["run", "B", "app.exe", "--follow"])
        #expect(separate(["run", "B", "app.exe", "--"]) == ["run", "B", "app.exe"])
    }

    @Test(
        "Other commands and incomplete run command lines are unchanged",
        arguments: [
            ["launch", "730", "--bottle", "Steam"],
            ["--help"],
            ["run", "B"],
            ["run", "--", "B", "app.exe", "-x"],
            ["help", "run", "-applaunch"]
        ]
    )
    func unchanged(_ arguments: [String]) {
        #expect(separate(arguments) == arguments)
    }
}
