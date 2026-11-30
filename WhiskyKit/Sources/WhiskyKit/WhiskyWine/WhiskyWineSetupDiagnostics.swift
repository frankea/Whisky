//
//  WhiskyWineSetupDiagnostics.swift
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

public struct WhiskyWineSetupDiagnostics: Codable, Sendable {
    public private(set) var sessionID = UUID()
    public private(set) var startedAt = Date()
    // SECURITY: Do not record secrets/tokens in diagnostics. This is user-shareable.
    // URLs below are safe to expose (public GitHub/CDN endpoints, no auth tokens).
    public private(set) var events: [String] = []

    /// Maximum number of diagnostic events to retain.
    public static let maxEventCount = 200
    /// Maximum report size in UTF-8 bytes to keep sharing manageable.
    public static let maxReportBytes = 8_000

    /// Overhead lines for report sections (header, network, progress, disk, separators).
    private static let reportSectionOverhead = 20

    private static let eventTimestampFormatter = Date.ISO8601FormatStyle()
    private static let issueURL = "https://github.com/frankea/Whisky/issues"

    public struct InstallAttempt: Codable, Sendable {
        public let startedAt: Date
        public let finishedAt: Date
        public let succeeded: Bool

        public init(startedAt: Date, finishedAt: Date, succeeded: Bool) {
            self.startedAt = startedAt
            self.finishedAt = finishedAt
            self.succeeded = succeeded
        }
    }

    /// Public version plist URL (safe to share)
    public var versionPlistURL: String?
    /// Public download URL (safe to share)
    public var downloadURL: String?
    /// Where the archive being installed came from: `github`, `mirror`, or
    /// `cached` for one already on disk from an earlier attempt.
    public var archiveSource: String?
    public var versionHTTPStatus: Int?
    public var downloadHTTPStatus: Int?
    /// What came back instead of the version plist, when it didn't parse.
    public var versionResponse: DownloadResponseSummary?
    /// What came back instead of the runtime archive, when it failed verification.
    public var downloadResponse: DownloadResponseSummary?

    public var bytesReceived: Int64 = 0
    public var bytesExpected: Int64 = 0
    public var lastProgressAt: Date?

    public var downloadStartedAt: Date?
    public var downloadFinishedAt: Date?
    public var installStartedAt: Date?
    public var installFinishedAt: Date?
    public private(set) var installAttempts: [InstallAttempt] = []

    public init() {}

    public mutating func reset() {
        sessionID = UUID()
        startedAt = Date()
        events = []
        resetDownloadState()
        installStartedAt = nil
        installFinishedAt = nil
        installAttempts = []
    }

    /// Resets download-related state while preserving install state.
    ///
    /// Install timestamps and attempts are intentionally preserved so that
    /// retrying a download does not lose install history.
    public mutating func resetDownloadState(reason: String? = nil) {
        versionPlistURL = nil
        downloadURL = nil
        archiveSource = nil
        versionHTTPStatus = nil
        downloadHTTPStatus = nil
        versionResponse = nil
        downloadResponse = nil
        bytesReceived = 0
        bytesExpected = 0
        lastProgressAt = nil
        downloadStartedAt = nil
        downloadFinishedAt = nil
        if let reason {
            record(reason)
        }
    }

    public mutating func record(_ message: String) {
        let timestamp = Date().formatted(Self.eventTimestampFormatter)
        events.append("[\(timestamp)] \(message)")
        if events.count > Self.maxEventCount {
            events.removeFirst(events.count - Self.maxEventCount)
        }
    }

    public mutating func recordProgress(bytesReceived: Int64, bytesExpected: Int64) {
        self.bytesReceived = bytesReceived
        self.bytesExpected = bytesExpected
        lastProgressAt = Date()
    }

    public mutating func recordInstallAttempt(startedAt: Date, finishedAt: Date, succeeded: Bool) {
        installAttempts.append(InstallAttempt(
            startedAt: startedAt,
            finishedAt: finishedAt,
            succeeded: succeeded
        ))
    }

    public func reportString(stage: String, error: String? = nil) -> String {
        let estimatedCapacity = max(Self.maxEventCount, events.count) + installAttempts.count
            + Self.reportSectionOverhead
        var lines: [String] = []
        lines.reserveCapacity(estimatedCapacity)

        appendHeaderLines(into: &lines, stage: stage, error: error)
        appendVersionLines(into: &lines)
        appendNetworkLines(into: &lines)
        appendProgressLines(into: &lines)
        appendInstallAttemptLines(into: &lines)
        appendDiskLines(into: &lines)

        return buildReport(prefixLines: lines, events: events, limit: Self.maxReportBytes)
    }

    private func appendHeaderLines(into lines: inout [String], stage: String, error: String?) {
        lines.append("WhiskyWine Setup Diagnostics (\(Self.issueURL))")
        lines.append("Session: \(sessionID.uuidString)")
        lines.append("Stage: \(stage)")
        lines.append("Generated: \(Date().formatted(Self.eventTimestampFormatter))")
        appendIfPresent("Error", value: error, into: &lines)
        lines.append("")
    }

    private func appendVersionLines(into lines: inout [String]) {
        lines.append(contentsOf: Self.versionSectionLines(for: WhiskyWineInstaller.whiskyWineInfo()))
    }

    /// Builds the `[VERSION]` section for a runtime record. Pure and `internal`
    /// so the rendering can be unit-tested with injected values; the production
    /// path reads the installed record via `WhiskyWineInstaller.whiskyWineInfo()`.
    /// The header is always emitted; the runtime/DXVK lines only when recorded.
    static func versionSectionLines(for info: WhiskyWineVersion?) -> [String] {
        var lines = ["[VERSION]"]
        if let version = info?.version.description {
            lines.append("WhiskyWine: \(version)")
        }
        if let dxvk = info?.dxvkVersion {
            lines.append("DXVK: \(dxvk)")
        }
        if let dxmt = info?.dxmtVersion {
            lines.append("DXMT: \(dxmt)")
        }
        lines.append("")
        return lines
    }

    private func appendNetworkLines(into lines: inout [String]) {
        lines.append("[NETWORK]")
        appendIfPresent("Version plist", value: sanitizedURLString(versionPlistURL), into: &lines)
        appendIfPresent("Version plist HTTP", value: versionHTTPStatus, into: &lines)
        appendIfPresent("Version plist response", value: versionResponse?.diagnosticDescription, into: &lines)
        appendIfPresent("Download URL", value: sanitizedURLString(downloadURL), into: &lines)
        appendIfPresent("Download source", value: archiveSource, into: &lines)
        appendIfPresent("Download HTTP", value: downloadHTTPStatus, into: &lines)
        appendIfPresent("Download response", value: downloadResponse?.diagnosticDescription, into: &lines)
        lines.append("")
    }

    private func appendProgressLines(into lines: inout [String]) {
        lines.append("[PROGRESS]")
        lines.append("Bytes received: \(bytesReceived)")
        lines.append("Bytes expected: \(bytesExpected)")
        appendIfPresent("Last progress", value: formattedTimestamp(lastProgressAt), into: &lines)
        appendIfPresent("Download started", value: formattedTimestamp(downloadStartedAt), into: &lines)
        appendIfPresent("Download finished", value: formattedTimestamp(downloadFinishedAt), into: &lines)
        appendIfPresent("Install started", value: formattedTimestamp(installStartedAt), into: &lines)
        appendIfPresent("Install finished", value: formattedTimestamp(installFinishedAt), into: &lines)
        lines.append("")
    }

    private func appendInstallAttemptLines(into lines: inout [String]) {
        guard !installAttempts.isEmpty else { return }
        lines.append("[INSTALL ATTEMPTS]")
        for (index, attempt) in installAttempts.enumerated() {
            let start = attempt.startedAt.formatted(Self.eventTimestampFormatter)
            let finish = attempt.finishedAt.formatted(Self.eventTimestampFormatter)
            let result = attempt.succeeded ? "success" : "failed"
            lines.append("Attempt \(index + 1): started \(start) finished \(finish) result \(result)")
        }
        lines.append("")
    }

    private func appendDiskLines(into lines: inout [String]) {
        lines.append("[DISK]")
        if let tmp = Self.availableDiskString(for: FileManager.default.temporaryDirectory) {
            lines.append("Temp available: \(tmp)")
        }
        if let appSupport = Self.availableDiskString(for: WhiskyWineInstaller.applicationFolder) {
            lines.append("App Support available: \(appSupport)")
        }
        lines.append("")
    }

    private func buildReport(prefixLines: [String], events: [String], limit: Int) -> String {
        var lines = prefixLines
        lines.append("[EVENTS]")

        let prefixString = lines.joined(separator: "\n")
        let prefixBytes = prefixString.utf8.count
        guard prefixBytes < limit else {
            return truncateReport(prefixString, limit: limit)
        }
        guard !events.isEmpty else { return prefixString }

        let availableBytes = limit - prefixBytes
        var includedEvents: [String] = []
        includedEvents.reserveCapacity(events.count)
        var usedBytes = 0

        for event in events.reversed() {
            let eventBytes = event.utf8.count + 1
            if usedBytes + eventBytes > availableBytes {
                break
            }
            includedEvents.append(event)
            usedBytes += eventBytes
        }

        guard !includedEvents.isEmpty else { return prefixString }
        return prefixString + "\n" + includedEvents.reversed().joined(separator: "\n")
    }

    private func formattedTimestamp(_ date: Date?) -> String? {
        guard let date else { return nil }
        return date.formatted(Self.eventTimestampFormatter)
    }

    private func sanitizedURLString(_ urlString: String?) -> String? {
        guard let urlString, let url = URL(string: urlString) else { return urlString }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return urlString }
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString ?? urlString
    }

    private func truncateReport(_ report: String, limit: Int) -> String {
        // Limit is based on UTF-8 byte count to keep shared output bounded.
        let utf8View = report.utf8
        guard utf8View.count > limit else { return report }

        var prefixBytes = utf8View.prefix(limit)
        // Drop trailing bytes until we have valid UTF-8 (handles incomplete multi-byte sequences).
        while !prefixBytes.isEmpty,
              String(bytes: prefixBytes, encoding: .utf8) == nil {
            prefixBytes = prefixBytes.dropLast()
        }

        guard let prefixString = String(bytes: prefixBytes, encoding: .utf8) else {
            return ""
        }
        let prefixView = prefixString[...]
        if let lastNewline = prefixView.lastIndex(of: "\n") {
            return String(prefixView[..<lastNewline])
        }
        if let lastWhitespace = prefixView.lastIndex(where: { $0.isWhitespace }) {
            return String(prefixView[..<lastWhitespace])
        }
        return String(prefixView)
    }

    private func appendIfPresent(_ label: String, value: (some CustomStringConvertible)?, into lines: inout [String]) {
        guard let value else { return }
        lines.append("\(label): \(value)")
    }

    private static func availableDiskString(for url: URL) -> String? {
        do {
            let values = try url.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])
            let importantBytes = values.volumeAvailableCapacityForImportantUsage
            let standardBytes = values.volumeAvailableCapacity.map(Int64.init)
            guard let bytes = importantBytes ?? standardBytes else { return nil }
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        } catch {
            return nil
        }
    }
}
