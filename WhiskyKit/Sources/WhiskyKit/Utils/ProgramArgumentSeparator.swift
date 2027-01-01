//
//  ProgramArgumentSeparator.swift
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

import Foundation

/// Moves the arguments meant for a launched program behind a `--` before
/// ArgumentParser reads the command line.
///
/// ArgumentParser reads a single-dash word such as `-applaunch` as a group of
/// short flags (`-a -p -p -l ...`). With `.allUnrecognized` the word still
/// reaches the program when none of its letters is a known short flag, but one
/// matching letter claims it: `-h` is help and `whisky run` has `-c`, so
/// `steam.exe -applaunch 730` printed run's help and `-cef-disable-gpu` failed
/// with "Unknown option '-e'". Windows programs use single-dash words like
/// these all the time. Behind `--` the parser takes every word as it is.
public enum ProgramArgumentSeparator {
    /// `arguments` with the program's arguments of `subcommand` behind one `--`.
    ///
    /// The program's arguments are the words after the subcommand's leading
    /// positionals that are not among `ownFlags`. Those flags stay in front of
    /// the `--` wherever they were written, so `--follow` after the path still
    /// belongs to the subcommand, as before. Words after a `--` the user wrote
    /// are the program's, unchanged, and a later `--` among them stays.
    ///
    /// - Parameters:
    ///   - arguments: The command line without the executable's own path.
    ///   - subcommand: The subcommand whose program arguments are separated;
    ///     any other command line is returned unchanged.
    ///   - positionalCount: How many positionals the subcommand reads before the
    ///     program's arguments, such as the bottle name and the path.
    ///   - ownFlags: Every spelling of the subcommand's own flags, help included.
    ///     The subcommand must take no option with a value.
    /// - Returns: The command line to parse.
    public static func separate(
        _ arguments: [String],
        subcommand: String,
        positionalCount: Int,
        ownFlags: Set<String>
    ) -> [String] {
        // The subcommand is the first word that isn't an option.
        guard let subcommandIndex = arguments.firstIndex(where: { !$0.hasPrefix("-") }),
              arguments[subcommandIndex] == subcommand
        else { return arguments }

        var leading = Array(arguments[...subcommandIndex])
        var own: [String] = []
        var program: [String] = []
        var positionals = 0
        var index = subcommandIndex + 1
        while index < arguments.count {
            let word = arguments[index]
            index += 1
            if word == "--" {
                // A `--` before the positionals are complete is left to the parser.
                guard positionals == positionalCount else { return arguments }
                program.append(contentsOf: arguments[index...])
                break
            }
            if positionals < positionalCount {
                leading.append(word)
                if !word.hasPrefix("-") {
                    positionals += 1
                }
            } else if ownFlags.contains(word) {
                own.append(word)
            } else {
                program.append(word)
            }
        }

        guard !program.isEmpty else { return leading + own }
        return leading + own + ["--"] + program
    }
}
