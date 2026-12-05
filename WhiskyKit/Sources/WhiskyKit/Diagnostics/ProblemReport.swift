//
//  ProblemReport.swift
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

/// What the reporter entered and picked in Report a Problem.
public struct ProblemReportRequest {
    /// What happened, in the reporter's words.
    public var whatHappened: String
    /// How to make it happen again; may be empty.
    public var steps: String
    /// Put in front of the title, such as the beta tag `[v4.8.10-beta.1]`.
    public var titlePrefix: String?
    /// The bottle the problem is in, if one was picked.
    public var bottle: Bottle?
    /// The program the problem is with, if one was picked.
    public var program: Program?
    /// The crash diagnosis for that program, if there is one.
    public var diagnosis: CrashDiagnosis?
    /// Whether bottle and program names may appear in the report.
    public var includeNames: Bool
    /// Extra context from the place the report was started, such as what
    /// Guided Troubleshooting tried. English, like the rest of the report.
    public var context: String?

    public init(
        whatHappened: String,
        steps: String = "",
        titlePrefix: String? = nil,
        bottle: Bottle? = nil,
        program: Program? = nil,
        diagnosis: CrashDiagnosis? = nil,
        includeNames: Bool = true,
        context: String? = nil
    ) {
        self.whatHappened = whatHappened
        self.steps = steps
        self.titlePrefix = titlePrefix
        self.bottle = bottle
        self.program = program
        self.diagnosis = diagnosis
        self.includeNames = includeNames
        self.context = context
    }
}

/// A redacted bug report: the link that opens it on GitHub and the full text
/// for the clipboard.
///
/// Section headings and labels stay English whatever the app's language, so
/// every report reads the same to the maintainer. Everything passes through
/// ``Redactor``: home paths, secrets, the Mac's names, and the bottle and
/// program names when the reporter leaves them out.
public struct ProblemReport: Equatable, Sendable {
    /// What goes into the form, before fitting.
    public let draft: IssueDraft
    /// The new-issue link, within GitHub's URL limit.
    public let link: IssueLink
    /// The whole report as Markdown, untrimmed, for the clipboard.
    public let fullText: String
    /// The names that were left out, for the ZIP export to leave out too.
    public let redactedNames: [String]

    /// How many log lines a report quotes before fitting.
    public static let logLineCount = 150

    /// Builds the report.
    ///
    /// - Parameters:
    ///   - request: What the reporter entered and picked.
    ///   - system: The system the report describes.
    ///   - logTail: The raw end of the log to quote, or `nil` for none. It is
    ///     redacted here.
    ///   - logHeader: The start of the same log, where Whisky names the bottle
    ///     it ran in. Only read for names to leave out; never quoted.
    @MainActor
    public init(request: ProblemReportRequest, system: SystemInfo, logTail: String?, logHeader: String? = nil) {
        // The quoted log can come from another bottle (the newest log when no
        // program is picked), so its header's bottle name is left out too.
        let names = Self.names(bottle: request.bottle, program: request.program)
            + Self.headerNames(inLog: logHeader ?? "") + Self.headerNames(inLog: logTail ?? "")
        let hidden = request.includeNames ? [] : Array(Set(names)).sorted()
        let clean: (String) -> String = {
            Redactor.redact(names: hidden, in: Redactor.redactLogText($0), minimumLength: 1)
        }

        let description = clean(request.whatHappened.trimmingCharacters(in: .whitespacesAndNewlines))
        let steps = clean(request.steps.trimmingCharacters(in: .whitespacesAndNewlines))
        let settings = request.bottle.map {
            clean(Self.settingsSection(bottle: $0, program: request.program, includeNames: request.includeNames))
        }
        let diagnosis = request.diagnosis.map { clean(Self.diagnosisSection($0)) }
        let contextSection = request.context.map { clean("**Context:**\n" + $0) }
        let log = logTail.map { clean($0) }.flatMap { $0.isEmpty ? nil : $0 }

        let draft = IssueDraft(
            title: Self.title(whatHappened: description, prefix: request.titlePrefix),
            description: description,
            steps: steps,
            whiskyVersion: system.appVersionDescription,
            engineVersion: system.engineVersion ?? "",
            marker: IssueURLBuilder.marker(
                engine: system.engineVersion, patternID: request.diagnosis?.matches.first?.pattern.id
            ),
            systemInfo: clean("**System**\n" + system.markdownList),
            settings: [settings, contextSection].compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty,
            diagnosis: diagnosis,
            logTail: log
        )
        self.draft = draft
        self.link = IssueURLBuilder.link(for: draft)
        self.fullText = Self.fullText(of: draft)
        self.redactedNames = hidden
    }

    /// The names a report can hide: the bottle's, and the program's with and
    /// without its extension.
    @MainActor
    static func names(bottle: Bottle?, program: Program?) -> [String] {
        var names: [String] = []
        if let bottle {
            names.append(bottle.settings.name)
        }
        if let program {
            names.append(program.name)
            names.append(program.url.deletingPathExtension().lastPathComponent)
        }
        return names
    }

    /// The names a Whisky log's header gives away: the bottle from its
    /// `Bottle Name:` lines, and from its `Arguments:` lines the program that
    /// ran and the folders it sits in under `drive_c`.
    ///
    /// The quoted log need not belong to the picked program (with none
    /// picked it is the newest log), so these go on the left-out list too.
    static func headerNames(inLog log: String) -> [String] {
        var names: [String] = []
        for line in log.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Bottle Name: ") {
                names.append(line.dropFirst("Bottle Name: ".count).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("Arguments: ") {
                names += programNames(inArguments: String(line.dropFirst("Arguments: ".count)))
            }
        }
        return names.filter { !$0.isEmpty }
    }

    /// Windows folders every bottle has, which identify nothing.
    static let sharedFolderNames: Set<String> = [
        "program files", "program files (x86)", "programdata", "users", "public", "windows",
        "system32", "syswow64", "appdata", "local", "roaming", "documents", "desktop"
    ]

    /// The executable an argument line runs, with and without its extension,
    /// and the folders above it inside the bottle, minus ``sharedFolderNames``.
    static func programNames(inArguments arguments: String) -> [String] {
        let pattern = #"(?:drive_c[\\/]+|\b[a-z]:[\\/]+)(.+?\.(?:exe|bat|cmd|com|msi|lnk))\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        var names: [String] = []
        let range = NSRange(arguments.startIndex..., in: arguments)
        for match in regex.matches(in: arguments, range: range) {
            guard let found = Range(match.range(at: 1), in: arguments) else { continue }
            let components = arguments[found].split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            guard let executable = components.last else { continue }
            names.append(executable)
            names.append((executable as NSString).deletingPathExtension)
            names += components.dropLast().filter { !sharedFolderNames.contains($0.lowercased()) }
        }
        return names
    }

    /// The title: the prefix, then the first line of what happened.
    static func title(whatHappened: String, prefix: String?, maxLength: Int = 80) -> String {
        let firstLine = whatHappened
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") } ?? ""
        let shortened = firstLine.count > maxLength
            ? String(firstLine.prefix(maxLength - 1)) + IssueURLBuilder.ellipsis
            : firstLine
        let prefix = prefix?.trimmingCharacters(in: .whitespaces) ?? ""
        return [prefix, shortened].filter { !$0.isEmpty }.joined(separator: " ")
    }

    @MainActor
    static func settingsSection(bottle: Bottle, program: Program?, includeNames: Bool) -> String {
        let settings = bottle.settings
        var lines = [includeNames ? "**Bottle:** \(settings.name)" : "**Bottle:** (name not included)"]
        lines.append("- Windows version: \(settings.windowsVersion)")
        lines.append("- Graphics backend: \(settings.graphicsBackend.rawValue)")
        lines.append("- DXVK Async: \(settings.dxvkAsync ? "on" : "off")")
        lines.append("- Enhanced Sync: \(settings.enhancedSync)")
        if let launcher = settings.detectedLauncher {
            lines.append("- Detected launcher: \(launcher.rawValue)")
        }
        if let program {
            lines.append("")
            lines.append(includeNames ? "**Program:** \(program.name)" : "**Program:** (name not included)")
            let backends = PreflightCollector.resolvedBackends(
                bottle: settings.graphicsBackend,
                programOverride: program.settings.overrides?.graphicsBackend,
                programURL: program.url,
                recommended: { GraphicsBackendResolver.resolution(for: $0) }
            )
            let reason = backends.reason?.exportName ?? "explicit choice"
            lines.append("- Runs on: \(backends.effective.rawValue) (\(reason))")
            lines.append("- Locale: \(program.settings.diagnosticLocale)")
            if program.settings.overrides != nil {
                lines.append("- Has per-program overrides")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func diagnosisSection(_ diagnosis: CrashDiagnosis) -> String {
        var lines = ["**Crash diagnosis**"]
        if let headline = diagnosis.headline {
            lines.append("- \(headline)")
        }
        if let category = diagnosis.primaryCategory {
            let confidence = diagnosis.primaryConfidence.map { " (\($0.displayName) confidence)" } ?? ""
            lines.append("- Category: \(category.exportName)\(confidence)")
        }
        if let exitCode = diagnosis.exitCode {
            lines.append("- Exit code: \(exitCode)")
        }
        let patterns = diagnosis.matches.prefix(3).map(\.pattern.id)
        if !patterns.isEmpty {
            lines.append("- Patterns: \(patterns.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    /// The whole report as one Markdown document, nothing trimmed.
    static func fullText(of draft: IssueDraft) -> String {
        var text = "### Description\n\n\(draft.description)\n\n"
        if !draft.steps.isEmpty {
            text += "### Steps to reproduce\n\n\(draft.steps)\n\n"
        }
        text += "### Diagnostics\n\n\(draft.marker)\n\n"
        text += [draft.systemInfo, draft.settings, draft.diagnosis].compactMap { $0 }.joined(separator: "\n\n")
        text += "\n"
        if let logTail = draft.logTail {
            text += "\n### Wine log (last lines)\n\n```\n\(logTail)\n```\n"
        }
        return text
    }

    /// The first few kilobytes of a log, where its header names the bottle,
    /// read off the main thread.
    public static func readLogHeader(_ url: URL?) async -> String? {
        guard let url else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let limit = 8 * 1_024
            guard let data = try? handle.read(upToCount: limit) else { return nil }
            return DiagnosticExporter.decodeLogText(data, mayBeCut: data.count == limit)
        }.value
    }

    /// How many lines are read before MoltenVK's details are left out, so a
    /// log full of them still quotes ``logLineCount`` lines of the run.
    static let rawLogLineCount = 2_000

    /// The last ``logLineCount`` lines of a log, read off the main thread,
    /// without MoltenVK's start-up details.
    public static func readLogTail(_ url: URL?) async -> String? {
        guard let url else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
            let raw = DiagnosticExporter.tailOfLogFile(url, lineCount: rawLogLineCount)
            return omittingMoltenVKDetails(raw)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .suffix(logLineCount)
                .joined(separator: "\n")
        }.value
    }

    /// A log with the indented lines under each `[mvk-info]` heading replaced
    /// by a count.
    ///
    /// Every Wine process that starts Vulkan has MoltenVK list its supported
    /// extensions (about 150) and the GPU's features, which otherwise fill the
    /// quoted log. The headings stay, and MoltenVK's warnings and errors are
    /// kept whole.
    static func omittingMoltenVKDetails(_ log: String) -> String {
        var kept: [String] = []
        var inDetails = false
        var omitted = 0
        let note = { (count: Int) in "\t(\(count) \(count == 1 ? "line" : "lines") of MoltenVK details left out)" }
        for line in log.split(separator: "\n", omittingEmptySubsequences: false) {
            if inDetails, line.hasPrefix("\t") {
                omitted += 1
                continue
            }
            if omitted > 0 {
                kept.append(note(omitted))
                omitted = 0
            }
            inDetails = line.hasPrefix("[mvk-info]")
            kept.append(String(line))
        }
        if omitted > 0 {
            kept.append(note(omitted))
        }
        return kept.joined(separator: "\n")
    }
}

/// The result line a beta tester pastes into their issue.
public enum BetaFeedback {
    /// Open issues labelled for beta testing, where testers report back.
    public static let issuesURL = URL(
        string: "https://github.com/frankea/Whisky/issues?q=is%3Aissue+is%3Aopen+label%3Abeta-testing"
    )

    /// One line saying whether the beta fixed the problem, and on what.
    ///
    /// - Parameters:
    ///   - tag: The beta's release tag, such as `v4.8.10-beta.1`.
    ///   - system: The Mac it was tried on.
    ///   - fixed: Whether the beta fixed the problem.
    /// - Returns: `Beta v4.8.10-beta.1: fixed. Mac15,6, Apple M3 Pro, macOS 15.2.0, Whisky 3.10.4 (52)`.
    public static func resultLine(tag: String, system: SystemInfo, fixed: Bool) -> String {
        let mac = [
            system.macModel,
            system.chip,
            "macOS \(system.macOSVersion)",
            "Whisky \(system.appVersionDescription)"
        ]
        .compactMap(\.self)
        .joined(separator: ", ")
        return "Beta \(tag): \(fixed ? "fixed" : "still broken"). \(mac)"
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
