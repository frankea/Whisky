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

extension ReportProblemSheet {
    private var exportOptions: ExportOptions {
        ExportOptions(
            includeFullLog: includeLog,
            redactedNames: report?.redactedNames ?? [],
            includeAppCrashReport: true
        )
    }

    private var archiveName: String {
        DiagnosticExporter.suggestedArchiveName(
            bottleName: selectedBottle?.settings.name,
            programName: selectedProgram?.name,
            options: exportOptions
        )
    }

    /// Opens the prefilled issue, saves the ZIP to Downloads and shows it in
    /// Finder, and puts the full report on the clipboard.
    func openOnGitHub() {
        guard let report else { return }
        isWorking = true
        status = nil
        Task {
            var savedZIP: URL?
            if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                let destination = downloads.appending(path: archiveName)
                do {
                    try await exportZIP(report, to: destination)
                    savedZIP = destination
                } catch {
                    saveFailure = error.localizedDescription
                }
            }
            copyToClipboard(report.fullText)
            if let savedZIP {
                NSWorkspace.shared.activateFileViewerSelecting([savedZIP])
            }
            // Last, so the browser ends up in front of Finder.
            NSWorkspace.shared.open(report.link.url)
            status = savedZIP.map {
                String(format: String(localized: "report.status.opened %@"), $0.lastPathComponent)
            } ?? String(localized: "report.status.openedWithoutZIP")
            isWorking = false
        }
    }

    func copyReport() {
        guard let report else { return }
        copyToClipboard(report.fullText)
        status = String(localized: "report.status.copied")
    }

    func saveZIP() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = archiveName
        panel.canCreateDirectories = true
        panel.begin { result in
            guard result == .OK, let destination = panel.url else { return }
            isWorking = true
            Task {
                do {
                    try await exportZIP(report, to: destination)
                    status = String(format: String(localized: "report.status.saved %@"), destination.lastPathComponent)
                } catch {
                    saveFailure = error.localizedDescription
                }
                isWorking = false
            }
        }
    }

    private func exportZIP(_ report: ProblemReport, to destination: URL) async throws {
        try await DiagnosticExporter.exportZIP(
            diagnosis: diagnosis,
            bottle: selectedBottle,
            program: selectedProgram,
            logFileURL: includeLog ? logFileURL : nil,
            timeline: remediationTimeline(),
            options: exportOptions,
            additionalFiles: ["issue.md": report.fullText],
            to: destination
        )
    }

    private func remediationTimeline() -> RemediationTimeline? {
        guard let program = selectedProgram else { return nil }
        let url = RemediationTimeline.url(forProgramAt: program.url, inBottleAt: program.bottle.url)
        let timeline = RemediationTimeline.load(from: url)
        return timeline.isEmpty ? nil : timeline
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
