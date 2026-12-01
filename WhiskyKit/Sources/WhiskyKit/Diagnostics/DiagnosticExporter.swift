// swiftlint:disable file_length
//
//  DiagnosticExporter.swift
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

/// Options controlling what content is included in a diagnostic export.
public struct ExportOptions: Sendable {
    /// Whether to include sensitive details (home paths, secret env values).
    /// Defaults to `false` (redacted by default).
    public var includeSensitiveDetails: Bool

    /// Whether to include remediation history in the export.
    public var includeRemediationHistory: Bool

    /// Whether to include the full log file in the ZIP export.
    public var includeFullLog: Bool

    /// Number of lines to include in the tail log excerpt.
    public var tailLineCount: Int

    /// Exact strings, such as bottle and program names, that every exported
    /// file has replaced with `<redacted>`. Ignored when sensitive details
    /// are included.
    public var redactedNames: [String]

    /// Whether the ZIP carries Whisky's newest macOS crash report
    /// (`~/Library/Logs/DiagnosticReports/Whisky*.ips`) when it is recent.
    public var includeAppCrashReport: Bool

    /// The crash report to include, when the caller already showed the
    /// reporter which one. `nil` takes the newest recent one at export time.
    public var appCrashReportURL: URL?

    public init(
        includeSensitiveDetails: Bool = false,
        includeRemediationHistory: Bool = true,
        includeFullLog: Bool = true,
        tailLineCount: Int = 500,
        redactedNames: [String] = [],
        includeAppCrashReport: Bool = false,
        appCrashReportURL: URL? = nil
    ) {
        self.includeSensitiveDetails = includeSensitiveDetails
        self.includeRemediationHistory = includeRemediationHistory
        self.includeFullLog = includeFullLog
        self.tailLineCount = tailLineCount
        self.redactedNames = redactedNames
        self.includeAppCrashReport = includeAppCrashReport
        self.appCrashReportURL = appCrashReportURL
    }
}

/// Exports diagnostic data as ZIP archives or Markdown reports.
///
/// All exported content passes through ``Redactor`` by default unless
/// ``ExportOptions/includeSensitiveDetails`` is set to `true`.
/// Follows the ``GPUDetection`` caseless-enum pattern.
///
/// ## Export Formats
///
/// - **ZIP**: Contains `report.md`, `crash.json`, `env.json`, settings files,
///   log files, and `system.json`. Created via `/usr/bin/ditto`. Everything
///   but `report.md` and `system.json` is optional: a report with no crash
///   has no `crash.json`, and one with no bottle has no bottle files.
/// - **Markdown**: A single paste-ready Markdown block for GitHub issues.
///   Always redacted regardless of options.
public enum DiagnosticExporter {
    // MARK: - ZIP Export

    /// Exports a complete diagnostic report as a ZIP archive at `destination`.
    ///
    /// `additionalFiles` maps file names to text written beside the report,
    /// redacted the same way.
    ///
    /// Creates a temporary directory containing all diagnostic files,
    /// compresses it via `/usr/bin/ditto`, and puts the archive at
    /// `destination` with ``saveArchive(_:to:)``, so a file already there is
    /// replaced only once the new archive is complete. The temporary files
    /// are removed either way.
    ///
    /// - Throws: ``DiagnosticExportError`` when the archive cannot be built,
    ///   or the file system's error when it cannot be saved. On failure
    ///   anything already at `destination` is left as it was.
    @MainActor
    // swiftlint:disable:next function_parameter_count
    public static func exportZIP(
        diagnosis: CrashDiagnosis?,
        bottle: Bottle?,
        program: Program?,
        logFileURL: URL?,
        timeline: RemediationTimeline?,
        options: ExportOptions = ExportOptions(),
        additionalFiles: [String: String] = [:],
        to destination: URL
    ) async throws {
        let context = ZIPExportContext(
            diagnosis: diagnosis,
            bottle: bottle,
            program: program,
            logFileURL: logFileURL,
            timeline: timeline,
            options: options,
            additionalFiles: additionalFiles
        )

        let archive = try await buildZIPArchive(context: context)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        // A cancelled export leaves nothing at the destination.
        try Task.checkCancellation()
        try saveArchive(archive, to: destination)
    }

    /// Puts a finished archive at `destination`, replacing what is there only on success.
    ///
    /// The archive is first copied next to the destination under a hidden
    /// temporary name; only then is it swapped in (or moved, when nothing is
    /// there yet). A copy that fails leaves the existing file untouched and no
    /// partial file behind.
    ///
    /// - Parameters:
    ///   - archive: The finished archive. It is copied, not moved.
    ///   - destination: Where the user chose to save it.
    /// - Throws: ``DiagnosticExportError/archiveMissing`` when `archive` does
    ///   not exist, or the file system's error.
    static func saveArchive(_ archive: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: archive.path(percentEncoded: false)) else {
            throw DiagnosticExportError.archiveMissing
        }
        // Staged in the destination's folder so the swap stays on one volume.
        let staged = destination.deletingLastPathComponent()
            .appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).partial")
        do {
            try fileManager.copyItem(at: archive, to: staged)
        } catch {
            // A copy that fails part way can leave a partial file behind.
            try? fileManager.removeItem(at: staged)
            throw error
        }
        do {
            if fileManager.fileExists(atPath: destination.path(percentEncoded: false)) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fileManager.moveItem(at: staged, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
    }

    // MARK: - Markdown Export

    /// Generates a Markdown diagnostic report suitable for pasting into GitHub issues.
    ///
    /// The report is always redacted (no sensitive details in clipboard copy).
    /// Includes system info, bottle config, diagnosis summary, matched patterns,
    /// suggested remediations, the remediation history, and environment keys
    /// (keys only, no values).
    ///
    /// - Parameters:
    ///   - diagnosis: The crash diagnosis to report, or `nil` when nothing crashed.
    ///   - bottle: The bottle that was analyzed, if any.
    ///   - program: The program that was analyzed, if any.
    ///   - timeline: The remediation cards already applied for `program`, if any.
    ///   - options: Export options. `includeRemediationHistory` decides whether
    ///     `timeline` is listed; `includeSensitiveDetails` and `includeFullLog`
    ///     are ignored because the copy is always redacted.
    /// - Returns: A Markdown string ready for pasting.
    @MainActor
    public static func generateMarkdownReport(
        diagnosis: CrashDiagnosis?,
        bottle: Bottle?,
        program: Program?,
        timeline: RemediationTimeline? = nil,
        options: ExportOptions = ExportOptions()
    ) async -> String {
        // Markdown copy is always redacted regardless of options
        let redactedOptions = ExportOptions(
            includeSensitiveDetails: false,
            includeRemediationHistory: options.includeRemediationHistory,
            includeFullLog: false,
            tailLineCount: options.tailLineCount,
            redactedNames: options.redactedNames
        )
        return generateReportMarkdown(
            diagnosis: diagnosis,
            bottle: bottle,
            program: program,
            timeline: timeline,
            options: redactedOptions
        )
    }

    // MARK: - Internal Content Generators

    /// Generates the main report.md content.
    @MainActor
    static func generateReportMarkdown(
        diagnosis: CrashDiagnosis?,
        bottle: Bottle?,
        program: Program?,
        timeline: RemediationTimeline? = nil,
        options: ExportOptions
    ) -> String {
        var markdown = "## Whisky Diagnostic Report\n\n**Generated:** \(Date().formatted())\n\n"

        markdown += generateSystemInfoSection()
        if let bottle {
            markdown += generateBottleConfigSection(bottle: bottle)
        }
        if let program {
            markdown += "### Program\n\n- **Program:** \(program.name)\n\n"
        }
        if let diagnosis {
            markdown += generateDiagnosisSummarySection(diagnosis: diagnosis)
            markdown += generateMatchedPatternsSection(diagnosis: diagnosis, options: options)
            markdown += generateSuggestedRemediationsSection(diagnosis: diagnosis)
        }
        markdown += generateRemediationHistorySection(timeline: timeline, options: options)
        if let bottle {
            markdown += generateRockstarLayoutSection(bottle: bottle, options: options)
            markdown += generateEnvironmentKeysSection(bottle: bottle)
        }

        return scrub(markdown, options: options)
    }

    /// Removes this Mac's identifying names and the names the options list,
    /// unless sensitive details were asked for. Home paths and secrets are
    /// handled where each value is produced, since some of them (a path in
    /// `program-settings.json`) are kept on purpose.
    static func scrub(_ text: String, options: ExportOptions) -> String {
        guard !options.includeSensitiveDetails else { return text }
        // JSON files carry a name with quotes or backslashes escaped, so match that form too.
        let names = options.redactedNames + options.redactedNames.map(jsonEscaped)
        // Names the reporter chose to leave out go at any length.
        return Redactor.redact(names: names, in: Redactor.redactIdentity(text), minimumLength: 1)
    }

    @MainActor
    private static func generateSystemInfoSection() -> String {
        "### System Info\n\n" + SystemInfo.current().markdownList + "\n"
    }

    @MainActor
    private static func generateBottleConfigSection(bottle: Bottle) -> String {
        var section = "### Bottle Config\n\n"
        section += "- **Bottle:** \(bottle.settings.name)\n"
        section += "- **Windows Version:** \(bottle.settings.windowsVersion)\n"
        section += "- **Graphics Backend:** \(bottle.settings.graphicsBackend)\n"
        section += "- **DXVK Async:** \(bottle.settings.dxvkAsync ? "Enabled" : "Disabled")\n"
        section += "- **Enhanced Sync:** \(bottle.settings.enhancedSync)\n"
        section += "\n"
        return section
    }

    @MainActor
    private static func generateDiagnosisSummarySection(diagnosis: CrashDiagnosis) -> String {
        var section = "### Diagnosis Summary\n\n"
        if let headline = diagnosis.headline {
            section += "**\(headline)**\n\n"
        }
        if let category = diagnosis.primaryCategory, let confidence = diagnosis.primaryConfidence {
            section += "- **Primary Category:** \(category.exportName)\n"
            section += "- **Confidence:** \(confidence.displayName)\n"
        }
        if let exitCode = diagnosis.exitCode {
            section += "- **Exit Code:** \(exitCode)\n"
        }
        if !diagnosis.categoryCounts.isEmpty {
            section += "\n**Category Counts:**\n"
            for (category, count) in diagnosis.categoryCounts.sorted(by: { $0.value > $1.value }) {
                section += "- \(category.exportName): \(count)\n"
            }
        }
        section += "\n"
        return section
    }

    @MainActor
    private static func generateMatchedPatternsSection(diagnosis: CrashDiagnosis, options: ExportOptions) -> String {
        guard !diagnosis.matches.isEmpty else { return "" }
        var section = "### Matched Patterns\n\n"
        for diagMatch in diagnosis.matches.prefix(5) {
            let conf = ConfidenceTier(score: diagMatch.pattern.confidence).displayName
            section += "- **\(diagMatch.pattern.id)** [\(diagMatch.pattern.category.exportName)]"
            section += " (\(conf) confidence)\n"
            if !diagMatch.captures.isEmpty {
                // Captures are log text (a DLL's full path, say), so they get the log's redaction.
                let captures = diagMatch.captures.joined(separator: ", ")
                let shown = options.includeSensitiveDetails ? captures : Redactor.redactLogText(captures)
                section += "  - Captures: \(shown)\n"
            }
        }
        section += "\n"
        return section
    }

    @MainActor
    private static func generateSuggestedRemediationsSection(diagnosis: CrashDiagnosis) -> String {
        guard !diagnosis.applicableRemediationIds.isEmpty else { return "" }
        let (_, remediations) = PatternLoader.loadDefaults()
        let resolved = diagnosis.remediations(from: remediations)
        guard !resolved.isEmpty else { return "" }

        var section = "### Suggested Remediations\n\n"
        for action in resolved {
            section += "- **\(action.title)** [\(action.risk) risk]: \(action.whatWillChange)\n"
        }
        section += "\n"
        return section
    }

    /// Lists the remediation cards already applied for the program, newest first.
    ///
    /// Empty unless ``ExportOptions/includeRemediationHistory`` is set and
    /// `timeline` has entries.
    static func generateRemediationHistorySection(
        timeline: RemediationTimeline?,
        options: ExportOptions
    ) -> String {
        guard options.includeRemediationHistory, let timeline, !timeline.isEmpty else { return "" }
        let formatter = ISO8601DateFormatter()
        var section = "### Remediation History\n\n"
        for entry in exportedTimeline(timeline, options: options).entries.reversed() {
            section += "- \(formatter.string(from: entry.timestamp)): **\(entry.actionTitle)** (`\(entry.actionId)`)"
            switch (entry.beforeValue, entry.afterValue) {
            case let (before?, after?): section += " \(before) -> \(after)"
            case let (nil, after?): section += " \(after)"
            case let (before?, nil): section += " \(before) -> unset"
            case (nil, nil): break
            }
            section += "\n"
        }
        section += "\n"
        return section
    }

    @MainActor
    private static func generateEnvironmentKeysSection(bottle: Bottle) -> String {
        var section = "### Environment Keys\n\n"
        let env = Wine.constructWineEnvironment(for: bottle, environment: [:])
        let sortedKeys = env.keys.sorted()
        section += sortedKeys.joined(separator: ", ")
        section += "\n"
        return section
    }

    /// Generates a JSON string with bottle settings summary.
    @MainActor
    static func bottleSettingsSummary(bottle: Bottle) -> String {
        var info: [String: String] = [:]
        info["name"] = bottle.settings.name
        info["windowsVersion"] = "\(bottle.settings.windowsVersion)"
        info["graphicsBackend"] = "\(bottle.settings.graphicsBackend)"
        info["dxvkAsync"] = "\(bottle.settings.dxvkAsync)"
        info["enhancedSync"] = "\(bottle.settings.enhancedSync)"
        info["metalHud"] = "\(bottle.settings.metalHud)"
        info["metalValidation"] = "\(bottle.settings.metalValidation)"
        info["dxrEnabled"] = "\(bottle.settings.dxrEnabled)"
        info["shaderCacheEnabled"] = "\(bottle.settings.shaderCacheEnabled)"
        info["avxEnabled"] = "\(bottle.settings.avxEnabled)"
        info["sequoiaCompatMode"] = "\(bottle.settings.sequoiaCompatMode)"
        info["launcherCompatibilityMode"] = "\(bottle.settings.launcherCompatibilityMode)"

        return dictionaryToJSON(info)
    }

    /// Generates a JSON string with program settings summary.
    ///
    /// Launch arguments are free text the user typed and routinely carry
    /// tokens and passwords, so they get the same scrubbing as a log line
    /// unless sensitive details were asked for.
    @MainActor
    static func programSettingsSummary(program: Program, options: ExportOptions) -> String {
        var info: [String: String] = [:]
        info["name"] = program.name
        info["path"] = Redactor.redactHomePaths(program.url.path(percentEncoded: false))
        info["locale"] = program.settings.diagnosticLocale
        info["arguments"] = options.includeSensitiveDetails
            ? program.settings.arguments
            : Redactor.redactLogText(program.settings.arguments)
        info["hasOverrides"] = "\(program.settings.overrides != nil)"
        // Why Recommended picked what it did, so a black-window report shows
        // whether the program was steered to DXVK (#372).
        let backends = PreflightCollector.resolvedBackends(
            bottle: program.bottle.settings.graphicsBackend,
            programOverride: program.settings.overrides?.graphicsBackend,
            programURL: program.url,
            recommended: { GraphicsBackendResolver.resolution(for: $0) }
        )
        info["graphicsBackend"] = backends.effective.rawValue
        info["graphicsBackendReason"] = backends.reason?.exportName ?? "explicit choice"
        info["libcefBesideExecutable"] = ChromiumFrontEnd.shipsCEF(beside: program.url) ? "yes" : "no"

        return dictionaryToJSON(info)
    }

    /// Generates a JSON string with environment variables, redacted as configured.
    @MainActor
    static func generateEnvironmentJSON(bottle: Bottle, options: ExportOptions) -> String {
        let env = Wine.constructWineEnvironment(for: bottle, environment: [:])
        let redacted = Redactor.redactEnvironment(env, includeSensitive: options.includeSensitiveDetails)
        return dictionaryToJSON(redacted)
    }

    /// Generates a JSON string with system information.
    static func generateSystemInfoJSON() async -> String {
        dictionaryToJSON(SystemInfo.current().dictionary)
    }
}

// MARK: - DiagnosticExporter ZIP Building

extension DiagnosticExporter {
    /// Builds the archive in a fresh temporary directory and returns its URL.
    /// On failure the temporary directory is removed.
    @MainActor
    fileprivate static func buildZIPArchive(context: ZIPExportContext) async throws -> URL {
        let baseName = archiveBaseName(
            bottleName: context.bottle?.settings.name,
            programName: context.program?.name,
            options: context.options
        )
        let dateString = formatDateForFilename(Date())
        let zipFilename = "\(baseName)-\(dateString).zip"

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let contentDir = tempDir.appendingPathComponent(baseName, isDirectory: true)
        let zipURL = tempDir.appendingPathComponent(zipFilename)

        let content = await prepareZIPContent(context: context)

        do {
            try await Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: contentDir) }
                writeZIPContent(content: content, contentDir: contentDir, context: context)
                try compressZIP(from: contentDir, to: zipURL)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }

        return zipURL
    }

    @MainActor
    fileprivate static func prepareZIPContent(context: ZIPExportContext) async -> ZIPContent {
        let options = context.options
        return await ZIPContent(
            reportMarkdown: generateReportMarkdown(
                diagnosis: context.diagnosis,
                bottle: context.bottle,
                program: context.program,
                timeline: context.timeline,
                options: options
            ),
            bottleSummary: context.bottle.map { scrub(bottleSettingsSummary(bottle: $0), options: options) },
            programSummary: context.program.map {
                scrub(programSettingsSummary(program: $0, options: options), options: options)
            },
            systemInfo: generateSystemInfoJSON(),
            environmentJSON: context.bottle.map {
                scrub(generateEnvironmentJSON(bottle: $0, options: options), options: options)
            }
        )
    }

    fileprivate static func writeZIPContent(content: ZIPContent, contentDir: URL, context: ZIPExportContext) {
        do {
            try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)
            try content.reportMarkdown.write(
                to: contentDir.appendingPathComponent("report.md"),
                atomically: true,
                encoding: .utf8
            )

            if let diagnosis = context.diagnosis {
                try writeCrashJSON(diagnosis, contentDir: contentDir, options: context.options)
            }

            let optionalFiles: [(String, String?)] = [
                ("env.json", content.environmentJSON),
                ("bottle-settings.json", content.bottleSummary),
                ("program-settings.json", content.programSummary)
            ]
            for case let (name, text?) in optionalFiles {
                try text.write(to: contentDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            for (name, text) in context.additionalFiles {
                try scrub(Redactor.redactLogText(text), options: context.options).write(
                    to: contentDir.appendingPathComponent(sanitizedFileName(name)),
                    atomically: true,
                    encoding: .utf8
                )
            }

            writeLogFiles(contentDir: contentDir, context: context)
            if context.options.includeAppCrashReport {
                writeAppCrashReport(contentDir: contentDir, options: context.options)
            }

            try content.systemInfo.write(
                to: contentDir.appendingPathComponent("system.json"),
                atomically: true,
                encoding: .utf8
            )

            if context.options.includeRemediationHistory, let timeline = context.timeline {
                try remediationHistoryJSON(exportedTimeline(timeline, options: context.options))
                    .write(to: contentDir.appendingPathComponent("remediation-history.json"))
            }
        } catch {
            // Best effort
        }
    }

    /// Writes `crash.json`. Captures are redacted before encoding: JSON
    /// escapes the slashes in a path, which the path redaction would no
    /// longer recognise afterwards.
    fileprivate static func writeCrashJSON(
        _ diagnosis: CrashDiagnosis,
        contentDir: URL,
        options: ExportOptions
    ) throws {
        let crashEncoder = JSONEncoder()
        crashEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        crashEncoder.dateEncodingStrategy = .iso8601
        let redactCapture: (String) -> String = options.includeSensitiveDetails ? { $0 } : {
            scrub(Redactor.redactLogText($0), options: options)
        }
        let crashData = try crashEncoder.encode(CrashDiagnosisCodableWrapper(diagnosis, capture: redactCapture))
        let crashJSON = String(data: crashData, encoding: .utf8) ?? ""
        try scrub(crashJSON, options: options).write(
            to: contentDir.appendingPathComponent("crash.json"),
            atomically: true,
            encoding: .utf8
        )
    }

    /// The timeline as it goes into an export: before and after values pass
    /// through ``Redactor`` like the logs do, and lose the names the options
    /// leave out, unless sensitive details were asked for. Values are recorded redacted already; this keeps an export
    /// safe whatever a future remediation records.
    static func exportedTimeline(_ timeline: RemediationTimeline, options: ExportOptions) -> RemediationTimeline {
        guard !options.includeSensitiveDetails else { return timeline }
        var redacted = RemediationTimeline()
        for entry in timeline.entries {
            redacted.record(RemediationTimelineEntry(
                timestamp: entry.timestamp,
                actionId: entry.actionId,
                actionTitle: entry.actionTitle,
                beforeValue: entry.beforeValue.map { scrub(Redactor.redactLogText($0), options: options) },
                afterValue: entry.afterValue.map { scrub(Redactor.redactLogText($0), options: options) }
            ))
        }
        return redacted
    }

    /// The `remediation-history.json` written into the ZIP.
    static func remediationHistoryJSON(_ timeline: RemediationTimeline) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(timeline)
    }

    fileprivate static func writeLogFiles(contentDir: URL, context: ZIPExportContext) {
        guard let logURL = context.logFileURL else { return }

        if context.options.includeFullLog,
           FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)),
           let logContent = try? String(contentsOf: logURL, encoding: .utf8) {
            let redacted = context.options.includeSensitiveDetails ? logContent
                : scrub(Redactor.redactLogText(logContent), options: context.options)
            try? redacted.write(
                to: contentDir.appendingPathComponent("wine.log"),
                atomically: true,
                encoding: .utf8
            )
        }

        let tailText = tailOfLogFile(logURL, lineCount: context.options.tailLineCount)
        let redactedTail = context.options.includeSensitiveDetails ? tailText
            : scrub(Redactor.redactLogText(tailText), options: context.options)
        try? redactedTail.write(
            to: contentDir.appendingPathComponent("wine.tail.log"),
            atomically: true,
            encoding: .utf8
        )
    }

    /// Compresses `contentDir` into `zipURL` with `ditto`.
    ///
    /// - Throws: ``DiagnosticExportError/compressionFailed(status:)`` when
    ///   ditto exits nonzero, ``DiagnosticExportError/archiveMissing`` when it
    ///   reports success without writing the archive, or the launch error.
    static func compressZIP(
        from contentDir: URL,
        to zipURL: URL,
        ditto: URL = URL(fileURLWithPath: "/usr/bin/ditto")
    ) throws {
        let process = Process()
        process.executableURL = ditto
        process.arguments = [
            "-c",
            "-k",
            "--norsrc",
            contentDir.path(percentEncoded: false),
            zipURL.path(percentEncoded: false)
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DiagnosticExportError.compressionFailed(status: process.terminationStatus)
        }
        guard FileManager.default.fileExists(atPath: zipURL.path(percentEncoded: false)) else {
            throw DiagnosticExportError.archiveMissing
        }
    }

    fileprivate struct ZIPExportContext {
        let diagnosis: CrashDiagnosis?
        let bottle: Bottle?
        let program: Program?
        let logFileURL: URL?
        let timeline: RemediationTimeline?
        let options: ExportOptions
        let additionalFiles: [String: String]
    }

    fileprivate struct ZIPContent {
        let reportMarkdown: String
        let bottleSummary: String?
        let programSummary: String?
        let systemInfo: String
        let environmentJSON: String?
    }
}

// MARK: - DiagnosticExporter Helpers

extension DiagnosticExporter {
    /// Sanitizes a name for use in filenames by replacing non-alphanumeric characters with hyphens.
    static func sanitizeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return name.unicodeScalars
            .map { allowed.contains($0) ? String($0) : "-" }
            .joined()
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Formats a date for use in filenames: YYYYMMDD-HHmmss.
    static func formatDateForFilename(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }

    /// Reads the tail of a log file with a configurable line count.
    static func tailOfLogFile(_ url: URL, lineCount: Int) -> String {
        let maxBytesToRead = 256 * 1_024
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            let end = try handle.seekToEnd()
            let start = end > UInt64(maxBytesToRead) ? end - UInt64(maxBytesToRead) : 0
            try handle.seek(toOffset: start)

            let data = try handle.readToEnd() ?? Data()
            guard var text = String(data: data, encoding: .utf8) else {
                return "(Log tail unavailable: not UTF-8)"
            }

            guard !text.isEmpty else {
                return "(Log tail unavailable: empty)"
            }

            // If we started from the middle, drop the first partial line
            if start != 0, let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }

            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count <= lineCount {
                return lines.joined(separator: "\n")
            }
            return lines.suffix(lineCount).joined(separator: "\n")
        } catch {
            return "(Failed to read log tail: \(error.localizedDescription))"
        }
    }

    /// Converts a [String: String] dictionary to a pretty-printed JSON string.
    static func dictionaryToJSON(_ dict: [String: String]) -> String {
        let sorted = dict.sorted { $0.key < $1.key }
        var json = "{\n"
        for (index, pair) in sorted.enumerated() {
            json += "  \"\(jsonEscaped(pair.key))\": \"\(jsonEscaped(pair.value))\""
            if index < sorted.count - 1 {
                json += ","
            }
            json += "\n"
        }
        json += "}"
        return json
    }

    /// Escapes a string for a JSON string literal, control characters
    /// included, so a value with a newline (a launch argument, say) can't
    /// make the exported file unreadable.
    static func jsonEscaped(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case _ where scalar.value < 0x20:
                escaped += String(format: "\\u%04x", scalar.value)
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}

// MARK: - Codable Wrapper for CrashDiagnosis

/// Lightweight Codable wrapper for ``CrashDiagnosis`` to encode as JSON.
///
/// ``CrashDiagnosis`` itself contains non-Codable ``DiagnosisMatch`` entries,
/// so this wrapper encodes only the serializable portions.
struct CrashDiagnosisCodableWrapper: Codable {
    let primaryCategory: String?
    let primaryConfidence: String?
    let headline: String?
    let exitCode: Int32?
    let categoryCounts: [String: Int]
    let matchCount: Int
    let applicableRemediationIds: [String]
    let topMatches: [MatchSummary]

    struct MatchSummary: Codable {
        let patternId: String
        let category: String
        let confidence: Double
        let severity: String
        let lineIndex: Int
        let captures: [String]
    }

    /// - Parameters:
    ///   - diagnosis: The diagnosis to encode.
    ///   - capture: Applied to each capture, which is text out of the log.
    init(_ diagnosis: CrashDiagnosis, capture: (String) -> String = { $0 }) {
        self.primaryCategory = diagnosis.primaryCategory?.rawValue
        self.primaryConfidence = diagnosis.primaryConfidence?.rawValue
        self.headline = diagnosis.headline
        self.exitCode = diagnosis.exitCode
        self.categoryCounts = Dictionary(
            uniqueKeysWithValues: diagnosis.categoryCounts.map { ($0.key.rawValue, $0.value) }
        )
        self.matchCount = diagnosis.matches.count
        self.applicableRemediationIds = diagnosis.applicableRemediationIds
        self.topMatches = diagnosis.matches.prefix(20).map { diagMatch in
            MatchSummary(
                patternId: diagMatch.pattern.id,
                category: diagMatch.pattern.category.rawValue,
                confidence: diagMatch.pattern.confidence,
                severity: diagMatch.pattern.severity.rawValue,
                lineIndex: diagMatch.lineIndex,
                captures: diagMatch.captures.map(capture)
            )
        }
    }
}

// swiftlint:enable file_length
