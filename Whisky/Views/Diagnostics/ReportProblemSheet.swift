//
//  ReportProblemSheet.swift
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

/// What Report a Problem already knows from where it was opened.
struct ReportProblemContext: Identifiable {
    let id = UUID()
    var bottle: Bottle?
    var program: Program?
    var diagnosis: CrashDiagnosis?
    /// The log the diagnosis came from, when it is not the program's last log.
    var logFileURL: URL?
    /// Put in front of the issue title, such as a beta tag.
    var titlePrefix: String?
    /// English context for the report, such as what troubleshooting tried.
    var context: String?
}

/// Builds a redacted bug report and opens it as a prefilled GitHub issue.
///
/// Nothing is sent from the app: the reporter reviews and submits the issue
/// in their browser. The full report also goes to the clipboard, and a ZIP
/// with the whole log is saved to Downloads for them to drag into the issue.
struct ReportProblemSheet: View {
    let initial: ReportProblemContext

    @Environment(\.dismiss) var dismiss
    @ObservedObject private var bottleVM = BottleVM.shared

    @State var whatHappened = ""
    @State var steps = ""
    @State var selectedBottle: Bottle?
    @State var selectedProgram: Program?
    @State var includeNames = true
    @State var includeLog = true
    @State var report: ProblemReport?
    @State var isWorking = false
    @State var status: String?
    @State var saveFailure: String?
    /// The inputs `report` was built from; the buttons wait until it is current.
    @State var reportInputs: Inputs?
    /// Read once: it creates a Metal device and reads the engine's plists.
    @State var system: SystemInfo?
    /// Whisky's own recent crash report, offered for the ZIP when there is one.
    @State var recentCrashReport: URL?
    @State var includeCrashReport = false
    /// The log `report` quotes, so the ZIP uses that same file.
    @State var reportLogURL: URL?
    /// Why the picked program has no log to quote, whatever the log toggle
    /// says, or `nil` when it has one or no program is picked.
    @State var missingLogNotice: LocalizedStringKey?
    /// The export Open on GitHub or Save ZIP started, so Cancel can stop it.
    @State var exportTask: Task<Void, Never>?

    init(initial: ReportProblemContext) {
        self.initial = initial
        _selectedBottle = State(initialValue: initial.bottle)
        _selectedProgram = State(initialValue: initial.program)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    textFields
                    pickers
                    toggles
                    previewSection
                    publicNote
                }
                .padding(20)
            }
            Divider()
            footer
                .padding(16)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 560, idealHeight: 680)
        .task(id: inputs) { await rebuildReport() }
        .onAppear { recentCrashReport = DiagnosticExporter.recentAppCrashReport() }
        .onDisappear { cancelExport() }
        .onChange(of: selectedBottle) { _, bottle in
            if let program = selectedProgram, program.bottle.url != bottle?.url {
                selectedProgram = nil
            }
        }
        .alert(
            "diagnostics.export.saveFailed",
            isPresented: Binding(get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } }),
            presenting: saveFailure
        ) { _ in
            Button("button.ok") {}
        } message: { reason in
            Text(reason)
        }
    }
}

// MARK: - Sections

extension ReportProblemSheet {
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("report.title")
                .font(.title2)
                .fontWeight(.semibold)
            Text("report.intro")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var textFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeledEditor(
                "report.whatHappened", text: $whatHappened,
                placeholder: "report.whatHappened.placeholder", identifier: "report.whatHappened"
            )
            labeledEditor(
                "report.steps", text: $steps, placeholder: "report.steps.placeholder", identifier: "report.steps"
            )
        }
    }

    private func labeledEditor(
        _ title: LocalizedStringKey,
        text: Binding<String>,
        placeholder: LocalizedStringKey,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .fontWeight(.medium)
            TextEditor(text: text)
                .accessibilityIdentifier(identifier)
                .font(.body)
                .frame(minHeight: 64, maxHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(.textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private var pickers: some View {
        HStack(spacing: 16) {
            Picker("report.bottle", selection: $selectedBottle) {
                Text("report.none").tag(nil as Bottle?)
                ForEach(bottleVM.bottles) { bottle in
                    Text(bottle.settings.name).tag(bottle as Bottle?)
                }
            }
            Picker("report.program", selection: $selectedProgram) {
                Text("report.none").tag(nil as Program?)
                ForEach(selectedBottle?.programs ?? []) { program in
                    Text(program.name).tag(program as Program?)
                }
            }
            .disabled(selectedBottle == nil)
        }
    }

    private var toggles: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("report.includeNames", isOn: $includeNames)
            Toggle(isOn: $includeLog) {
                VStack(alignment: .leading) {
                    Text("report.includeLog")
                    Text("report.includeLog.detail")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // Whisky records a log only for programs it starts, so a
                    // game started from Steam has none of its own (#382).
                    // Shown only for the program it was built for, not while a
                    // newly picked one is still being looked at.
                    if let missingLogNotice, reportInputs?.programURL == selectedProgram?.url,
                       reportInputs?.bottleURL == selectedBottle?.url {
                        Text(missingLogNotice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if recentCrashReport != nil {
                Toggle(isOn: $includeCrashReport) {
                    VStack(alignment: .leading) {
                        Text("report.includeCrashReport")
                        Text("report.includeCrashReport.detail")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// The files a ZIP export would hold with the current choices.
    private var zipContents: [String] {
        var files = ["issue.md", "report.md", "system.json"]
        if selectedBottle != nil {
            files += ["bottle-settings.json", "env.json"]
        }
        if selectedProgram != nil {
            files.append("program-settings.json")
        }
        if diagnosis != nil {
            files.append("crash.json")
        }
        if reportLogURL != nil {
            files += ["wine.log", "wine.tail.log"]
        }
        if ReportExportSnapshot.remediationTimeline(for: selectedProgram) != nil {
            files.append("remediation-history.json")
        }
        if includeCrashReport, let recentCrashReport {
            files.append(recentCrashReport.lastPathComponent)
        }
        return files
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("report.preview")
                .fontWeight(.medium)
            if report?.link.wasTrimmed == true {
                Label("report.preview.trimmed", systemImage: "scissors")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                Text(report?.link.previewText ?? "")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .accessibilityIdentifier("report.preview")
                    // A new identity per text: selectable text otherwise keeps
                    // announcing the first version to VoiceOver and UI tests.
                    .id(report?.link.previewText ?? "")
            }
            .frame(height: 220)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(.textBackgroundColor)))
            Text(String(format: String(localized: "report.zipContents %@"), zipContents.joined(separator: ", ")))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var publicNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("report.public", systemImage: "globe")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let discussions = IssueURLBuilder.discussionsURL {
                Link("report.discussions", destination: discussions)
                    .font(.callout)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("report.status")
            }
            HStack {
                Button("button.cancel", role: .cancel) {
                    cancelExport()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                if isWorking {
                    ProgressView().controlSize(.small)
                }
                Button("report.saveZIP") { saveZIP() }
                    .disabled(!canSubmit)
                Button("report.copy") { copyReport() }
                    .disabled(!canSubmit)
                Button("report.openOnGitHub") { openOnGitHub() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
    }

    private var canSubmit: Bool {
        !isWorking && report != nil && reportInputs == inputs
            && !whatHappened.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Building the report

extension ReportProblemSheet {
    /// Everything the report depends on, so it is rebuilt when any of it changes.
    struct Inputs: Hashable {
        var whatHappened: String
        var steps: String
        var bottleURL: URL?
        var programURL: URL?
        var includeNames: Bool
        var includeLog: Bool
    }

    var inputs: Inputs {
        Inputs(
            whatHappened: whatHappened,
            steps: steps,
            bottleURL: selectedBottle?.url,
            programURL: selectedProgram?.url,
            includeNames: includeNames,
            includeLog: includeLog
        )
    }

    /// The diagnosis belongs to the program it was made for.
    var diagnosis: CrashDiagnosis? {
        selectedProgram?.url == initial.program?.url ? initial.diagnosis : nil
    }

    /// The log to quote: the one the report was opened with, the program's
    /// last log, or the newest log when no program is picked.
    var logFileURL: URL? {
        if selectedProgram?.url == initial.program?.url, let url = initial.logFileURL,
           FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            return url
        }
        return DiagnosticExporter.reportLogFileURL(for: selectedProgram, in: selectedBottle)
    }

    func rebuildReport() async {
        // Typing restarts this task, so the report is built once typing pauses.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let built = inputs
        let availableLog = logFileURL
        let logURL = includeLog ? availableLog : nil
        let tail = await ProblemReport.readLogTail(logURL)
        let header = await ProblemReport.readLogHeader(logURL)
        guard !Task.isCancelled else { return }
        let system = self.system ?? SystemInfo.current()
        self.system = system
        report = ProblemReport(
            request: ProblemReportRequest(
                whatHappened: whatHappened,
                steps: steps,
                titlePrefix: initial.titlePrefix,
                bottle: selectedBottle,
                program: selectedProgram,
                diagnosis: diagnosis,
                includeNames: includeNames,
                context: initial.context
            ),
            system: system,
            logTail: tail,
            logHeader: header
        )
        reportLogURL = logURL
        missingLogNotice = Self.missingLogNotice(for: selectedProgram, availableLog: availableLog)
        reportInputs = built
    }
}
