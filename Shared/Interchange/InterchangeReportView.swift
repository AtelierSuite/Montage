import CoreMedia
import MontageEngine
import MontageFormats
import SwiftUI

/// What a project lost or had changed on its way in from another editor or
/// out to one, as the report's lines, whichever way it went.
struct InterchangeReport {
    struct Row: Identifiable {
        let id: UUID
        let message: String
        let clipName: String?
        let time: CMTime?
    }

    struct Section: Identifiable {
        let id: String
        let symbol: String
        /// How many there are, as "3 effects couldn't be imported".
        let summary: String
        let header: LocalizedStringKey
        var footer: LocalizedStringKey?
        let rows: [Row]
    }

    let title: String
    let subtitle: String
    let source: String
    let allClear: LocalizedStringKey
    let sections: [Section]

    /// The project's own name takes the place of a timeline's without one.
    init(_ report: ImportReport, timelineName: String?, documentName: String) {
        let name = timelineName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = name.isEmpty ? documentName : name
        subtitle = String(localized: "ImportReport.Title")
        source = String(format: String(localized: "ImportReport.Source"), report.format.displayName)
        allClear = "ImportReport.AllClear"
        sections = ImportReport.Category.allCases.compactMap { category in
            let rows = report.items(in: category).map { Row(id: $0.id, message: $0.issue.message, clipName: $0.clipName, time: $0.time) }
            guard !rows.isEmpty else { return nil }
            func summary(_ key: String.LocalizationValue) -> String { String(format: String(localized: key), rows.count) }
            return switch category {
            case .unsupportedEffect:
                Section(id: category.rawValue, symbol: "wand.and.sparkles", summary: summary("ImportReport.Summary.UnsupportedEffect"),
                        header: "ImportReport.Section.UnsupportedEffect", rows: rows)
            case .missingMedia:
                Section(id: category.rawValue, symbol: "questionmark.folder", summary: summary("ImportReport.Summary.MissingMedia"),
                        header: "ImportReport.Section.MissingMedia", footer: "ImportReport.MissingMediaNote", rows: rows)
            case .notImported:
                Section(id: category.rawValue, symbol: "minus.circle", summary: summary("ImportReport.Summary.NotImported"),
                        header: "ImportReport.Section.NotImported", rows: rows)
            case .changed:
                Section(id: category.rawValue, symbol: "arrow.triangle.2.circlepath", summary: summary("ImportReport.Summary.Changed"),
                        header: "ImportReport.Section.Changed", rows: rows)
            }
        }
    }

    init(_ report: ExportReport, documentName: String) {
        title = documentName
        subtitle = String(localized: "ExportReport.Title")
        source = String(format: String(localized: "ExportReport.Source"), report.format.displayName)
        allClear = "ExportReport.AllClear"
        sections = ExportReport.Category.allCases.compactMap { category in
            let rows = report.items(in: category).map { Row(id: $0.id, message: $0.issue.message, clipName: $0.clipName, time: $0.time) }
            guard !rows.isEmpty else { return nil }
            func summary(_ key: String.LocalizationValue) -> String { String(format: String(localized: key), rows.count) }
            return switch category {
            case .leftOut:
                Section(id: category.rawValue, symbol: "minus.circle", summary: summary("ExportReport.Summary.LeftOut"),
                        header: "ImportReport.Section.NotImported", rows: rows)
            case .montageOnly:
                Section(id: category.rawValue, symbol: "eye.slash", summary: summary("ExportReport.Summary.MontageOnly"),
                        header: "ExportReport.Section.MontageOnly", footer: "ExportReport.MontageOnlyNote", rows: rows)
            case .changed:
                Section(id: category.rawValue, symbol: "arrow.triangle.2.circlepath", summary: summary("ImportReport.Summary.Changed"),
                        header: "ImportReport.Section.Changed", rows: rows)
            case .missingMedia:
                Section(id: category.rawValue, symbol: "questionmark.folder", summary: summary("ImportReport.Summary.MissingMedia"),
                        header: "ImportReport.Section.MissingMedia", rows: rows)
            }
        }
    }
}

/// A report shown once a project's in or out: a line for each kind of
/// thing, then each thing, with the clip it was on and where.
struct InterchangeReportView: View {
    let report: InterchangeReport
    /// The project's frames, to say where things were as timecode.
    let frames: FrameTime
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(report.source)
                    if report.sections.isEmpty {
                        Label(report.allClear, systemImage: "checkmark.circle")
                    }
                    ForEach(report.sections) { section in
                        Label(section.summary, systemImage: section.symbol)
                    }
                }
                ForEach(report.sections) { section in
                    Section {
                        ForEach(section.rows) { row(for: $0) }
                    } header: {
                        Text(section.header)
                    } footer: {
                        if let footer = section.footer { Text(footer) }
                    }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            .frame(minWidth: 480, minHeight: 360)
            #endif
            .navigationTitle(report.title)
            .navigationSubtitle(report.subtitle)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm, action: dismiss)
                }
            }
        }
    }

    private func row(for row: InterchangeReport.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.message)
            let place = [row.clipName, row.time.map(frames.timecode)].compactMap { $0 }
            if !place.isEmpty {
                Text(place.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
