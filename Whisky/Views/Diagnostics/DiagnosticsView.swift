// swiftlint:disable file_length
//
//  DiagnosticsView.swift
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

import SwiftUI
import WhiskyKit

/// Main diagnostics view with summary-first layout of crash diagnosis results.
struct DiagnosticsView: View {
    let diagnosis: CrashDiagnosis?
    let logText: String
    let programName: String
    let bottleName: String
    let timestamp: Date

    var onAction: ((RemediationAction) -> Void)?
    var onAnalyze: (() -> Void)?
    /// When set, the remediation cards execute through
    /// ``RemediationExecutor`` and report inline. A caller-provided
    /// `onAction` still wins. Without either, the cards have no Apply.
    var applyBottle: Bottle?
    /// The program whose diagnosis is shown. Cards applied through
    /// ``RemediationExecutor`` are added to its remediation history, which
    /// the diagnostic export can include.
    var applyProgramURL: URL?
    /// The log the diagnosis was made from, for Report This Problem. Every
    /// caller passes it: without it the report quotes no log, since any other
    /// log could be another run's.
    var reportLogFileURL: URL?

    @Environment(\.dismiss) private var dismiss

    @State private var applyFeedback: String?
    @State private var activeCategoryFilter: CrashCategory?
    @State private var searchText: String = ""
    @State private var logFilterMode: LogFilterMode = .all
    @State private var isLogExpanded: Bool = false
    @State private var isOtherSuggestionsExpanded: Bool = false
    @State private var reportProblem: ReportProblemContext?

    private var effectiveOnAction: ((RemediationAction) -> Void)? {
        if let onAction {
            return onAction
        }
        guard let applyBottle else { return nil }
        return { action in
            RemediationExecutor.apply(action, to: applyBottle, programURL: applyProgramURL) { message in
                withAnimation { applyFeedback = message }
            }
        }
    }

    private var resolvedRemediations: [RemediationAction] {
        guard let diagnosis else { return [] }
        let (_, remediations) = PatternLoader.loadDefaults()
        // A card whose change is already in place (a reset to Recommended on
        // a Recommended bottle) would apply as a silent no-op.
        return diagnosis.remediations(from: remediations).filter { action in
            applyBottle.map { action.wouldChange($0.settings) } ?? true
        }
    }

    private var primaryRemediations: [RemediationAction] {
        resolvedRemediations.filter { action in
            guard let diagnosis else { return false }
            let confidence = confidenceTier(for: action, diagnosis: diagnosis)
            return confidence != .low
        }
    }

    private var lowConfidenceRemediations: [RemediationAction] {
        resolvedRemediations.filter { action in
            guard let diagnosis else { return false }
            let confidence = confidenceTier(for: action, diagnosis: diagnosis)
            return confidence == .low
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                if geometry.size.width >= 700 {
                    splitLayout
                } else {
                    verticalLayout
                }
            }

            Divider()

            // Every presentation of this view is a sheet, and a sheet with no
            // control of its own can only be left through the cancel chord.
            HStack {
                Button("report.reportThisProblem") {
                    reportProblem = reportContext
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .sheet(item: $reportProblem) { context in
            ReportProblemSheet(initial: context)
        }
    }

    /// What Report This Problem starts with: this diagnosis, its program and
    /// bottle, and the log it was made from.
    private var reportContext: ReportProblemContext {
        let program = applyProgramURL.flatMap { url in
            applyBottle?.programs.first { $0.url == url }
        }
        return ReportProblemContext(
            bottle: applyBottle,
            program: program,
            diagnosis: diagnosis,
            logFileURL: reportLogFileURL
        )
    }

    // MARK: - Split Layout (>= 700pt)

    private var splitLayout: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerSection
                    if let diagnosis, !diagnosis.isEmpty {
                        headlineDiagnosis(diagnosis)
                        categoryCountPills(diagnosis)
                        remediationCardsSection
                    } else {
                        emptyStateView
                    }
                }
                .padding()
            }
            .frame(minWidth: 320, idealWidth: 350, maxWidth: 420)

            LogViewerView(
                logText: logText,
                matches: diagnosis?.matches ?? [],
                filterMode: $logFilterMode,
                activeCategoryFilter: $activeCategoryFilter,
                searchText: $searchText
            )
        }
    }

    // MARK: - Vertical Layout (< 700pt)

    private var verticalLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                if let diagnosis, !diagnosis.isEmpty {
                    headlineDiagnosis(diagnosis)
                    categoryCountPills(diagnosis)
                    remediationCardsSection
                    logDisclosureSection
                } else {
                    emptyStateView
                    logDisclosureSection
                }
            }
            .padding()
        }
    }
}

// MARK: - Header

extension DiagnosticsView {
    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(programName)
                    .font(.headline)
                HStack(spacing: 4) {
                    Text(bottleName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\u{2022}")
                        .foregroundStyle(.tertiary)
                    Text(timestamp, style: .relative)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }
}

// MARK: - Headline Diagnosis

extension DiagnosticsView {
    private func headlineDiagnosis(_ diagnosis: CrashDiagnosis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let category = diagnosis.primaryCategory {
                    Image(systemName: category.sfSymbol)
                        .font(.title2)
                        .foregroundStyle(colorForCategory(category))
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let headline = diagnosis.displayHeadline {
                        Text(headline)
                            .font(.title3)
                            .fontWeight(.semibold)
                    }

                    if let confidence = diagnosis.primaryConfidence {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(colorForConfidence(confidence))
                                .frame(width: 8, height: 8)
                            Text(confidence.confidenceLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Expandable "Why this diagnosis" reasoning
            if let primaryCategory = diagnosis.primaryCategory {
                let matchCount = diagnosis.categoryCounts[primaryCategory] ?? 0
                DisclosureGroup("Why this diagnosis") {
                    Text(whyReasoning(diagnosis: diagnosis, matchCount: matchCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.controlBackgroundColor))
        )
    }

    private func whyReasoning(diagnosis: CrashDiagnosis, matchCount: Int) -> String {
        guard let category = diagnosis.primaryCategory,
              let confidence = diagnosis.primaryConfidence
        else {
            return String(localized: "diagnostics.why.noPatterns")
        }

        // The quoted log text is data and stays as it is.
        let matchedLines = diagnosis.matches
            .filter { $0.pattern.category == category }
            .prefix(3)
            .map { String(localized: "diagnostics.why.line \($0.lineIndex + 1) \(String($0.lineText.prefix(80)))") }

        let summary = String(
            localized: "diagnostics.why.summary \(matchCount) \(category.displayName) \(confidence.confidenceLabel)"
        )
        return ([summary] + matchedLines).joined(separator: "\n")
    }
}

// MARK: - Category Count Pills

extension DiagnosticsView {
    private func categoryCountPills(_ diagnosis: CrashDiagnosis) -> some View {
        let sortedCategories = diagnosis.categoryCounts
            .sorted { $0.value > $1.value }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sortedCategories, id: \.key) { category, count in
                    Button {
                        if activeCategoryFilter == category {
                            activeCategoryFilter = nil
                            logFilterMode = .all
                        } else {
                            activeCategoryFilter = category
                            logFilterMode = .category(category)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: category.sfSymbol)
                                .font(.caption2)
                            Text("\(category.displayName): \(count)")
                                .font(.caption)
                                .fontWeight(.medium)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(
                                    activeCategoryFilter == category
                                        ? colorForCategory(category).opacity(0.2)
                                        : Color(.controlBackgroundColor)
                                )
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    activeCategoryFilter == category
                                        ? colorForCategory(category)
                                        : Color.secondary.opacity(0.3),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Remediation Cards

extension DiagnosticsView {
    private var remediationCardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let applyFeedback {
                Label(applyFeedback, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            ForEach(primaryRemediations) { action in
                RemediationCardView(
                    action: action,
                    confidenceTier: diagnosis.map { confidenceTier(for: action, diagnosis: $0) } ?? .low,
                    onAction: effectiveOnAction
                )
            }

            if !lowConfidenceRemediations.isEmpty {
                DisclosureGroup(
                    isExpanded: $isOtherSuggestionsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(lowConfidenceRemediations) { action in
                            RemediationCardView(
                                action: action,
                                confidenceTier: .low,
                                onAction: effectiveOnAction
                            )
                        }
                    }
                } label: {
                    Text("Other things to try")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Log Section

extension DiagnosticsView {
    private var logDisclosureSection: some View {
        DisclosureGroup(isExpanded: $isLogExpanded) {
            LogViewerView(
                logText: logText,
                matches: diagnosis?.matches ?? [],
                filterMode: $logFilterMode,
                activeCategoryFilter: $activeCategoryFilter,
                searchText: $searchText
            )
            .frame(minHeight: 300)
        } label: {
            Text("Raw Log Output")
                .font(.subheadline)
        }
    }
}

// MARK: - Empty State

extension DiagnosticsView {
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("No diagnosis available")
                .font(.headline)
            Text("Run the program to generate a crash diagnosis, or analyze the latest log.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let onAnalyze {
                Button("Analyze latest log") {
                    onAnalyze()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

// MARK: - Helpers

extension DiagnosticsView {
    private func confidenceTier(for action: RemediationAction, diagnosis: CrashDiagnosis) -> ConfidenceTier {
        var bestConfidence: Double = 0
        for match in diagnosis.matches {
            guard let actionIds = match.pattern.remediationActionIds,
                  actionIds.contains(action.id)
            else {
                continue
            }
            bestConfidence = max(bestConfidence, match.pattern.confidence)
        }
        return ConfidenceTier(score: bestConfidence)
    }

    func colorForCategory(_ category: CrashCategory) -> Color {
        switch category {
        case .coreCrashFatal:
            .red
        case .graphics:
            .orange
        case .dependenciesLoading:
            .blue
        case .prefixFilesystem:
            .purple
        case .networkingLaunchers:
            .cyan
        case .antiCheatUnsupported:
            .gray
        case .otherUnknown:
            .secondary
        }
    }

    func colorForConfidence(_ tier: ConfidenceTier) -> Color {
        switch tier {
        case .high:
            .green
        case .medium:
            .yellow
        case .low:
            .gray
        }
    }
}

// swiftlint:enable file_length
