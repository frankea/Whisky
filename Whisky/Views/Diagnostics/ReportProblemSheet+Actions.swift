//
//  ReportProblemSheet+Actions.swift
//  Whisky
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
import SwiftUI
import UniformTypeIdentifiers
import WhiskyKit

// MARK: - Actions

/// Everything an export uses, captured when the button is pressed, so the
/// ZIP matches the report the reporter reviewed even if the sheet changes
/// while a save panel is open or the export runs.
@MainActor
struct ReportExportSnapshot {
    let report: ProblemReport
    let diagnosis: CrashDiagnosis?
    let bottle: Bottle?
    let program: Program?
    let logFileURL: URL?
    let options: ExportOptions

    var archiveName: String {
        DiagnosticExporter.suggestedArchiveName(
            bottleName: bottle?.settings.name,
            programName: program?.name,
            options: options
        )
    }

    func export(to destination: URL) async throws {
        try await DiagnosticExporter.exportZIP(
            diagnosis: diagnosis,
            bottle: bottle,
            program: program,
            logFileURL: logFileURL,
            timeline: Self.remediationTimeline(for: program),
            options: options,
            additionalFiles: ["issue.md": report.fullText],
            to: destination
        )
    }

    /// The remediation history an export of `program` carries, or `nil` when
    /// there is none. The sheet lists `remediation-history.json` from this too.
    static func remediationTimeline(for program: Program?) -> RemediationTimeline? {
        guard let program else { return nil }
        let url = RemediationTimeline.url(forProgramAt: program.url, inBottleAt: program.bottle.url)
        let timeline = RemediationTimeline.load(from: url)
        return timeline.isEmpty ? nil : timeline
    }
}

extension ReportProblemSheet {
    /// The current report and export inputs, or `nil` before a report is built.
    var exportSnapshot: ReportExportSnapshot? {
        guard let report else { return nil }
        return ReportExportSnapshot(
            report: report,
            diagnosis: diagnosis,
            bottle: selectedBottle,
            program: selectedProgram,
            // The log the preview was built from, not a newer one written since.
            logFileURL: reportLogURL,
            options: ExportOptions(
                includeFullLog: includeLog,
                redactedNames: report.redactedNames,
                includeAppCrashReport: includeCrashReport,
                // The report the sheet listed, not a newer one found at export time.
                appCrashReportURL: includeCrashReport ? recentCrashReport : nil
            )
        )
    }

    /// Saves the ZIP to Downloads and shows it in Finder, puts the full report
    /// on the clipboard, then opens the prefilled issue.
    ///
    /// Nothing leaves the Mac until the browser opens, so a failed save or a
    /// Cancel while the ZIP is being written stops before the clipboard and
    /// the browser.
    func openOnGitHub() {
        guard let snapshot = exportSnapshot else { return }
        isWorking = true
        status = nil
        exportTask = Task {
            defer { isWorking = false }
            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            else {
                saveFailure = String(localized: "report.error.noDownloads")
                return
            }
            let destination = Self.unusedURL(for: downloads.appending(path: snapshot.archiveName))
            do {
                try await snapshot.export(to: destination)
            } catch {
                if !Task.isCancelled {
                    saveFailure = error.localizedDescription
                }
                return
            }
            guard !Task.isCancelled else { return }
            copyToClipboard(snapshot.report.fullText)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            // Last, so the browser ends up in front of Finder.
            NSWorkspace.shared.open(snapshot.report.link.url)
            status = String(format: String(localized: "report.status.opened %@"), destination.lastPathComponent)
        }
    }

    func copyReport() {
        guard let report else { return }
        copyToClipboard(report.fullText)
        status = String(localized: "report.status.copied")
    }

    func saveZIP() {
        guard let snapshot = exportSnapshot else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = snapshot.archiveName
        panel.canCreateDirectories = true
        // Busy while the panel is up, so Open on GitHub can't start a second export.
        isWorking = true
        panel.begin { result in
            guard result == .OK, let destination = panel.url else {
                isWorking = false
                return
            }
            exportTask = Task {
                defer { isWorking = false }
                do {
                    try await snapshot.export(to: destination)
                    guard !Task.isCancelled else { return }
                    status = String(format: String(localized: "report.status.saved %@"), destination.lastPathComponent)
                } catch {
                    if !Task.isCancelled {
                        saveFailure = error.localizedDescription
                    }
                }
            }
        }
    }

    /// `url`, or `name-2.zip`, `name-3.zip`… when something is already there,
    /// so Open on GitHub never replaces a file without asking.
    static func unusedURL(for url: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path(percentEncoded: false)) else { return url }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for number in 2 ... 99 {
            let candidate = folder.appending(path: "\(stem)-\(number).\(ext)")
            if !fileManager.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
        }
        return folder.appending(path: "\(stem)-\(UUID().uuidString).\(ext)")
    }

    /// Stops an export in progress, so nothing it would do afterwards
    /// (the clipboard, Finder, the browser) happens.
    func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Whether the picked bottle and program are the ones the report was
    /// opened about. Both count: a report opened with no program keeps its
    /// diagnosis only while its bottle is still picked.
    var isOpeningProgram: Bool {
        selectedProgram?.url == initial.program?.url && selectedBottle?.url == initial.bottle?.url
    }

    /// The log to quote: the one the report was opened with, the program's
    /// last log, or the newest log when no program is picked. A diagnosis
    /// describes the run it was opened with, so once that run's log is gone
    /// no other run's log stands in for it.
    var logFileURL: URL? {
        let fallback = DiagnosticExporter.reportLogFileURL(for: selectedProgram, in: selectedBottle)
        guard isOpeningProgram else { return fallback }
        return DiagnosticExporter.reportLogFileURL(
            openedWith: initial.logFileURL, diagnosed: initial.diagnosis != nil, fallback: fallback,
            bottleURL: selectedProgram?.bottle.url ?? selectedBottle?.url
        )
    }

    /// The notice for a picked program with no log to quote: one for a
    /// program Whisky never recorded a log for, another for one whose
    /// recorded log, or the log the report was opened with, was moved,
    /// deleted or failed the report's checks.
    @MainActor
    static func missingLogNotice(
        for program: Program?,
        availableLog: URL?,
        openedWithLog: Bool
    ) -> LocalizedStringKey? {
        guard let program, availableLog == nil else { return nil }
        let hadLog = openedWithLog || program.settings.lastLogFileURL != nil
        return hadLog ? "report.includeLog.unavailable" : "report.includeLog.none"
    }
}
