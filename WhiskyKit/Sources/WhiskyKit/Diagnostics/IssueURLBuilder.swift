//
//  IssueURLBuilder.swift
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

/// What a bug report says, before it is fitted into a link.
///
/// Every value is final text: redacted, in the order the report should keep
/// it. ``IssueURLBuilder`` decides how much of it fits.
public struct IssueDraft: Equatable, Sendable {
    /// The issue title.
    public var title: String
    /// What happened, in the reporter's words. Goes into the form's
    /// Description field.
    public var description: String
    /// How to make it happen again. Goes into Steps to reproduce.
    public var steps: String
    /// The app version for the Whisky version field.
    public var whiskyVersion: String
    /// The engine version for the Wine runtime version field.
    public var engineVersion: String
    /// The macOS dropdown option to select, matching its text exactly.
    public var macOSOption: String?
    /// The graphics backend dropdown option to select, matching its text exactly.
    public var graphicsBackendOption: String?
    /// The hidden line at the top of the Diagnostics field.
    public var marker: String
    /// System information, the most useful diagnostics section.
    public var systemInfo: String
    /// The bottle and program settings, if a bottle was picked.
    public var settings: String?
    /// The crash diagnosis, if there is one.
    public var diagnosis: String?
    /// Log lines, oldest first. Goes into the Wine logs field.
    public var logTail: String?

    public init(
        title: String,
        description: String,
        steps: String,
        whiskyVersion: String,
        engineVersion: String,
        macOSOption: String? = nil,
        graphicsBackendOption: String? = nil,
        marker: String,
        systemInfo: String,
        settings: String? = nil,
        diagnosis: String? = nil,
        logTail: String? = nil
    ) {
        self.title = title
        self.description = description
        self.steps = steps
        self.whiskyVersion = whiskyVersion
        self.engineVersion = engineVersion
        self.macOSOption = macOSOption
        self.graphicsBackendOption = graphicsBackendOption
        self.marker = marker
        self.systemInfo = systemInfo
        self.settings = settings
        self.diagnosis = diagnosis
        self.logTail = logTail
    }
}

/// One prefilled field of the bug report form.
public struct IssueField: Equatable, Sendable {
    /// The form field's `id` in `bug.yml`, which is also the query parameter.
    public let id: String
    /// The text the field is prefilled with.
    public let value: String
}

/// A new-issue link and exactly what it fills in.
public struct IssueLink: Equatable, Sendable {
    /// The link to open.
    public let url: URL
    /// The fields the link prefills, in order, after fitting.
    public let fields: [IssueField]
    /// Whether anything had to be shortened or left out to fit.
    public let wasTrimmed: Bool

    /// The prefilled text, field by field, as the reporter will see it on GitHub.
    public var previewText: String {
        fields
            .filter { $0.id != "template" }
            .map { "[\($0.id)]\n\($0.value)" }
            .joined(separator: "\n\n")
    }
}

/// Builds links that open the repository's Bug Report form already filled in.
///
/// GitHub prefills an issue form field when the query string names its `id`.
/// A URL over about 8 KB gets an HTTP 414 error page instead of the form, so
/// the whole link is kept within ``maxURLLength`` bytes. What doesn't fit
/// goes in priority order: the log excerpt loses its oldest lines first, then
/// the whole excerpt, then the diagnosis, the settings and the system info,
/// and only then are the reporter's own steps and description shortened.
public enum IssueURLBuilder {
    /// Where new issues are filed.
    public static let newIssueURL = "https://github.com/frankea/Whisky/issues/new"
    /// The issue form the link opens.
    public static let templateName = "bug.yml"
    /// Discussions, for people without a GitHub account to file an issue with.
    public static let discussionsURL = URL(string: "https://github.com/frankea/Whisky/discussions")
    /// The longest link this builds, in bytes. GitHub's limit is about 8 KB.
    public static let maxURLLength = 7_500

    /// Shown in place of the log lines that were trimmed to fit.
    static let trimmedLogNote = "[earlier lines trimmed; the full log is in the attached ZIP]"
    /// Appended to text that was cut short.
    static let ellipsis = "\u{2026}"

    /// The field ids this fills, which must exist in `bug.yml`.
    public static let fieldIDs = [
        "title", "description", "reproduce", "whisky-version", "wine-version",
        "mac-version", "graphics-backend", "diagnostics", "logs"
    ]

    // MARK: - Building the link

    /// The link for `draft`, no longer than `maxLength` bytes.
    ///
    /// - Parameters:
    ///   - draft: What the report says.
    ///   - maxLength: The byte budget for the whole URL.
    /// - Returns: The link and the text it carries.
    public static func link(for draft: IssueDraft, maxLength: Int = maxURLLength) -> IssueLink {
        var state = FitState(draft: draft)
        var trimmed = false

        if length(of: state) > maxLength {
            trimmed = true
            fitLog(&state, maxLength: maxLength)
        }
        // Whole diagnostics sections, least useful first.
        for path in [\FitState.diagnosis, \FitState.settings, \FitState.systemInfo]
            where length(of: state) > maxLength {
            state[keyPath: path] = nil
        }
        for path in [\FitState.steps, \FitState.description, \FitState.title] where length(of: state) > maxLength {
            truncate(&state, path, maxLength: maxLength)
        }

        let fields = state.fields
        return IssueLink(url: url(for: fields), fields: fields, wasTrimmed: trimmed)
    }

    /// The hidden marker at the top of the Diagnostics field, which lets
    /// reports be found and grouped by engine and crash pattern.
    ///
    /// - Parameters:
    ///   - engine: The engine version, such as `4.8.10-beta.1`.
    ///   - patternID: The diagnosis's top crash pattern id.
    /// - Returns: `<!-- whisky-report v1 engine=<engine> pattern=<id> -->`.
    public static func marker(engine: String?, patternID: String?) -> String {
        "<!-- whisky-report v1 engine=\(markerValue(engine)) pattern=\(markerValue(patternID)) -->"
    }

    /// A marker value with nothing that could end the comment or split it.
    static func markerValue(_ value: String?) -> String {
        let cleaned = (value ?? "")
            .components(separatedBy: .whitespacesAndNewlines).joined()
            .replacingOccurrences(of: "-->", with: "")
            .replacingOccurrences(of: "--", with: "-")
        return cleaned.isEmpty ? "none" : cleaned
    }

    // MARK: - Dropdown options

    /// The `mac-version` option in `bug.yml` for a macOS version.
    public static func macOSOption(major: Int, minor: Int) -> String {
        switch (major, minor) {
        case (15, 0 ... 4): "Sequoia (macOS 15.\(minor))"
        case (15, _): "Sequoia (macOS 15.5+)"
        case (26, _): "Tahoe (macOS 26)"
        case (27, _): "macOS 27"
        default: "Other (specify in description)"
        }
    }

    /// The `graphics-backend` option in `bug.yml` for a backend setting.
    public static func graphicsBackendOption(_ backend: GraphicsBackend) -> String {
        switch backend {
        case .recommended: "Recommended (auto)"
        case .d3dMetal: "D3DMetal"
        case .dxmt: "DXMT"
        case .dxvk: "DXVK"
        case .wined3d: "WineD3D"
        }
    }

    // MARK: - Encoding

    /// Characters that pass through a query value unencoded: RFC 3986's
    /// unreserved set. Everything else is percent-encoded, `+` and `&` included.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// `value` percent-encoded for a query string, UTF-8 byte by byte.
    static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func url(for fields: [IssueField]) -> URL {
        let query = fields.map { "\($0.id)=\(percentEncode($0.value))" }.joined(separator: "&")
        // The base is a constant and the query is fully percent-encoded, so
        // this always parses; the fallback only satisfies the type.
        return URL(string: "\(newIssueURL)?\(query)") ?? URL(fileURLWithPath: "/")
    }

    /// The byte length of the URL `state` produces.
    static func length(of state: FitState) -> Int {
        let fields = state.fields
        let query = fields.reduce(0) { $0 + $1.id.utf8.count + 2 + percentEncode($1.value).utf8.count } - 1
        return newIssueURL.utf8.count + 1 + max(query, 0)
    }

    // MARK: - Fitting

    /// The draft as it is being fitted. A `nil` section has been dropped.
    struct FitState {
        var title: String?
        var description: String?
        var steps: String?
        let whiskyVersion: String
        let engineVersion: String
        let macOSOption: String?
        let graphicsBackendOption: String?
        let marker: String
        var systemInfo: String?
        var settings: String?
        var diagnosis: String?
        var logLines: [Substring]
        var logWasTrimmed = false

        init(draft: IssueDraft) {
            title = draft.title
            description = draft.description
            steps = draft.steps
            whiskyVersion = draft.whiskyVersion
            engineVersion = draft.engineVersion
            macOSOption = draft.macOSOption
            graphicsBackendOption = draft.graphicsBackendOption
            marker = draft.marker
            systemInfo = draft.systemInfo
            settings = draft.settings
            diagnosis = draft.diagnosis
            logLines = draft.logTail.map { $0.split(separator: "\n", omittingEmptySubsequences: false) } ?? []
        }

        var diagnostics: String {
            ([marker] + [systemInfo, settings, diagnosis].compactMap { $0 }.filter { !$0.isEmpty })
                .joined(separator: "\n\n")
        }

        var logs: String {
            guard !logLines.isEmpty else { return "" }
            let lines = logLines.joined(separator: "\n")
            return logWasTrimmed ? IssueURLBuilder.trimmedLogNote + "\n" + lines : lines
        }

        var fields: [IssueField] {
            let pairs: [(String, String?)] = [
                ("template", IssueURLBuilder.templateName),
                ("title", title),
                ("description", description),
                ("reproduce", steps),
                ("whisky-version", whiskyVersion),
                ("wine-version", engineVersion),
                ("mac-version", macOSOption),
                ("graphics-backend", graphicsBackendOption),
                ("diagnostics", diagnostics),
                ("logs", logs)
            ]
            return pairs.compactMap { id, value in
                guard let value, !value.isEmpty else { return nil }
                return IssueField(id: id, value: value)
            }
        }
    }

    /// Keeps as many of the newest log lines as fit, or none.
    private static func fitLog(_ state: inout FitState, maxLength: Int) {
        let all = state.logLines
        guard !all.isEmpty else { return }
        // The most lines that fit, found by binary search: length only grows with lines kept.
        var low = 0
        var high = all.count
        while low < high {
            let mid = (low + high + 1) / 2
            var candidate = state
            candidate.logLines = Array(all.suffix(mid))
            candidate.logWasTrimmed = mid < all.count
            if length(of: candidate) <= maxLength {
                low = mid
            } else {
                high = mid - 1
            }
        }
        state.logLines = Array(all.suffix(low))
        state.logWasTrimmed = low > 0 && low < all.count
    }

    /// Shortens one text field, keeping as many leading characters as fit.
    private static func truncate(_ state: inout FitState, _ path: WritableKeyPath<FitState, String?>, maxLength: Int) {
        guard let text = state[keyPath: path], !text.isEmpty else { return }
        let characters = Array(text)
        var low = 0
        var high = characters.count
        while low < high {
            let mid = (low + high + 1) / 2
            var candidate = state
            candidate[keyPath: path] = String(characters.prefix(mid)) + ellipsis
            if length(of: candidate) <= maxLength {
                low = mid
            } else {
                high = mid - 1
            }
        }
        state[keyPath: path] = low == 0 ? nil : String(characters.prefix(low)) + ellipsis
    }
}
