//
//  DiagnosticExporter+Report.swift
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

// MARK: - Archive naming and extra files

extension DiagnosticExporter {
    /// How old Whisky's own crash report may be and still go into an export.
    static let appCrashReportMaxAge: TimeInterval = 7 * 24 * 60 * 60

    /// Where macOS writes the crash reports of the user's apps.
    static var diagnosticReportsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/DiagnosticReports", directoryHint: .isDirectory)
    }

    /// The file name an export is saved under: `Whisky-Diagnostics-<bottle>-<program>-<date>.zip`.
    ///
    /// A name the options redact is left out, and with neither name the
    /// archive is `Whisky-Report-<date>.zip`.
    public static func suggestedArchiveName(
        bottleName: String?,
        programName: String?,
        options: ExportOptions,
        date: Date = Date()
    ) -> String {
        let base = archiveBaseName(bottleName: bottleName, programName: programName, options: options)
        return "\(base)-\(formatDateForFilename(date)).zip"
    }

    /// The archive's name without the date or extension.
    static func archiveBaseName(bottleName: String?, programName: String?, options: ExportOptions) -> String {
        let hidden = options.includeSensitiveDetails ? [] : options.redactedNames
        let parts = [bottleName, programName]
            .compactMap(\.self)
            .filter { !hidden.contains($0) }
            .map(sanitizeName)
            .filter { !$0.isEmpty }
        guard bottleName != nil || programName != nil else { return "Whisky-Report" }
        return (["Whisky-Diagnostics"] + parts).joined(separator: "-")
    }

    /// A caller-supplied file name reduced to one safe path component.
    static func sanitizedFileName(_ name: String) -> String {
        let component = (name as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
        return component.isEmpty || component == "." || component == ".." ? "extra.txt" : component
    }

    /// Copies Whisky's newest recent crash report into the archive, redacted.
    static func writeAppCrashReport(contentDir: URL, options: ExportOptions) {
        guard let report = options.appCrashReportURL ?? newestAppCrashReport(in: diagnosticReportsFolder),
              let text = try? String(contentsOf: report, encoding: .utf8)
        else { return }
        let shown = options.includeSensitiveDetails ? text : scrub(Redactor.redactLogText(text), options: options)
        try? shown.write(
            to: contentDir.appendingPathComponent(sanitizedFileName(report.lastPathComponent)),
            atomically: true,
            encoding: .utf8
        )
    }

    /// Whisky's own crash report from the last week, if there is one, so the
    /// report sheet can offer to include it.
    public static func recentAppCrashReport() -> URL? {
        newestAppCrashReport(in: diagnosticReportsFolder)
    }

    /// The newest `Whisky*.ips` crash report in `folder`, if it was written
    /// within `maxAge` of `now`.
    ///
    /// Only the app's own reports count: a Wine process's crash report names
    /// the Windows program, not Whisky.
    static func newestAppCrashReport(
        in folder: URL,
        now: Date = Date(),
        maxAge: TimeInterval = appCrashReportMaxAge
    ) -> URL? {
        newestFile(in: folder) { url in
            url.pathExtension.lowercased() == "ips" && url.lastPathComponent.hasPrefix("Whisky")
        }
        .flatMap { $0.date >= now.addingTimeInterval(-maxAge) ? $0.url : nil }
    }

    /// The newest `.log` file in `folder`, for a report that names no program.
    static func newestLog(in folder: URL) -> URL? {
        newestFile(in: folder) { $0.pathExtension.lowercased() == "log" }?.url
    }

    /// The log a report should quote: the program's last run for a report
    /// about a program, the bottle's newest log for a report about a bottle,
    /// or the newest log Whisky wrote when neither is picked.
    ///
    /// A program's recorded log is used only while it is still a `.log` file
    /// in Whisky's logs folder. The path comes from the program's settings
    /// file, which travels with the bottle, so a bottle from somewhere else
    /// must not be able to point a report at any other file.
    @MainActor
    public static func reportLogFileURL(for program: Program?, in bottle: Bottle? = nil) -> URL? {
        if let program {
            // No fallback to the newest log here: it may come from another
            // program or bottle, whose names "leave names out" would not cover.
            return program.settings.lastLogFileURL.flatMap { isWhiskyLog($0, in: Wine.logsFolder) ? $0 : nil }
        }
        if let bottle {
            return newestLog(in: Wine.logsFolder, forBottleAt: bottle.url)
        }
        return newestLog(in: Wine.logsFolder)
    }

    /// The newest `.log` in `folder` whose header says it ran in the bottle
    /// at `bottleURL`, so a report about one bottle never quotes another's.
    static func newestLog(in folder: URL, forBottleAt bottleURL: URL) -> URL? {
        let marker = "Bottle URL: \(bottleURL.path)\n"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .creationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        )
        else { return nil }
        let logs = urls
            .filter { $0.pathExtension.lowercased() == "log" }
            .map { url -> (URL, Date) in
                let values = try? url.resourceValues(forKeys: keys)
                return (url, values?.contentModificationDate ?? values?.creationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
        for (url, _) in logs {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 4 * 1_024),
               String(bytes: data, encoding: .utf8)?.contains(marker) == true
               || String(bytes: data, encoding: .isoLatin1)?.contains(marker) == true {
                return url
            }
        }
        return nil
    }

    /// Whether `url` is a regular `.log` file directly inside `folder`, once
    /// symbolic links are resolved.
    static func isWhiskyLog(_ url: URL, in folder: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.pathExtension.lowercased() == "log",
              resolved.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
              == folder.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey])
        else { return false }
        return values.isRegularFile == true
    }

    /// The most recently modified regular file in `folder` that `matches`.
    private static func newestFile(in folder: URL, matching matches: (URL) -> Bool) -> (url: URL, date: Date)? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .creationDateKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            )
        } catch {
            return nil
        }
        return urls
            .filter(matches)
            .compactMap { url -> (url: URL, date: Date)? in
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else {
                    return nil
                }
                return (url, values.contentModificationDate ?? values.creationDate ?? .distantPast)
            }
            .max { $0.date < $1.date }
    }
}
