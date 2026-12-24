import MontageEngine
import MontageFormats
import SwiftUI

/// The "…" menu's Export, for everything the project can be exported as: a
/// video, which runs in the app's queue, carrying on in the background, or
/// its timeline for another editor. The queue's exports are a page of it.
struct ExportSheet: View {
    enum Kind: Hashable {
        /// A rendered video.
        case video
        /// The timeline, in a format other editors read.
        case timeline
    }

    enum Destination: Hashable {
        /// Saved through the Files exporter once it's rendered.
        case files
        /// Added to the photo library, as MP4 only.
        case photos
    }

    /// The sheet's pages past its first.
    enum Page: Hashable {
        case exports
    }

    let editor: ProjectEditor
    /// The project's name, for the file.
    let title: String

    /// The options last used, as the next export's starting point.
    @MainActor private static var lastSettings = ExportSettings()
    @MainActor private static var lastKind = Kind.video
    @MainActor private static var lastTimelineFormat = TimelineFormat.fcpxml

    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page] = []
    @State private var kind = ExportSheet.lastKind
    @State private var settings: ExportSettings
    @State private var destination = Destination.files
    @State private var rangeOnly = false
    @State private var timelineFormat = ExportSheet.lastTimelineFormat
    @State private var isShowingPhotosDenied = false
    /// The timeline's file once it's written, and what it left out.
    @State private var timelineFile: URL?
    @State private var timelineReport: ExportReport?
    @State private var isShowingTimelineMover = false
    @State private var isShowingTimelineReport = false
    @State private var timelineFailure: String?
    /// What a video export would leave out, asked about before it starts.
    @State private var videoOmission: String?
    @State private var isCheckingExport = false

    init(editor: ProjectEditor, title: String) {
        self.editor = editor
        self.title = title
        _settings = State(initialValue: Self.lastSettings.starting(for: editor.project.settings))
    }

    private var queue: ExportQueue { ExportCenter.queue }

    private var formats: [ExportFormat] {
        let supported = ExportFormat.allCases.filter { queue.exporter.supports($0) }
        return destination == .photos ? supported.filter(\.canSaveToPhotos) : supported
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    Picker("Export.Kind", selection: $kind) {
                        Text("Export.Kind.Video").tag(Kind.video)
                        Text("Export.Kind.Timeline").tag(Kind.timeline)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                switch kind {
                case .video: videoOptions
                case .timeline: timelineOptions
                }
                if !queue.jobs.isEmpty {
                    Section {
                        NavigationLink(value: Page.exports) {
                            Label("Export.Progress.Title", systemImage: "list.bullet")
                        }
                    }
                }
            }
            .navigationTitle("Export.Title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Export.Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCheckingExport {
                        ProgressView()
                    } else {
                        Button("Export.Action", systemImage: "checkmark") { Task { await start() } }
                            .disabled(!editor.canExport)
                    }
                }
            }
            .navigationDestination(for: Page.self) { _ in
                ExportsView(queue: queue) { dismiss() }
            }
            .onChange(of: destination) { _, _ in
                if !formats.contains(settings.format) { settings.format = .mp4 }
            }
            .alert("Export.Photos.NotAllowed", isPresented: $isShowingPhotosDenied) {
                Button("Library.ImportFailed.OK") {}
            } message: {
                Text("Export.Photos.NotAllowed.Message")
            }
            // Written when asked for, then saved wherever the user chooses.
            .fileMover(isPresented: $isShowingTimelineMover, file: timelineFile) { result in
                switch result {
                case .success:
                    // Left open to say what was left out; closed once it's read.
                    if timelineReport?.isEmpty == false { isShowingTimelineReport = true } else { dismiss() }
                case .failure(let error):
                    timelineFailure = error.localizedDescription
                }
                discardTimelineFile()
            } onCancellation: {
                discardTimelineFile()
            }
            .sheet(isPresented: $isShowingTimelineReport, onDismiss: { dismiss() }) {
                if let timelineReport {
                    InterchangeReportView(
                        report: InterchangeReport(timelineReport, documentName: title),
                        frames: FrameTime(frameDuration: editor.project.settings.frameDuration)
                    ) { isShowingTimelineReport = false }
                }
            }
            .alert("FCPXMLExport.Failed.Title", isPresented: isShowingTimelineFailure, presenting: timelineFailure) { _ in
                Button("ProjectImport.Failed.OK") { timelineFailure = nil }
            } message: { failure in
                Text(failure)
            }
            .alert("Export.LeftOut.Title", isPresented: isShowingVideoOmission, presenting: videoOmission) { _ in
                Button("Export.Cancel", role: .cancel) { videoOmission = nil }
                Button("Export.LeftOut.Continue") {
                    videoOmission = nil
                    Task { await startVideo() }
                }
            } message: { message in
                Text(message)
            }
        }
    }

    @ViewBuilder
    private var videoOptions: some View {
        Section {
            Picker("Export.Destination", selection: $destination) {
                Label("Export.Destination.Files", systemImage: "folder").tag(Destination.files)
                Label("Export.Destination.Photos", systemImage: "photo.on.rectangle").tag(Destination.photos)
            }
        } footer: {
            if destination == .photos { Text("Export.Destination.Photos.Footer") }
        }
        Section {
            ExportOptionsForm(
                settings: $settings, formats: formats,
                projectSettings: editor.project.settings, duration: editor.project.duration,
                hasCaptions: !editor.project.captions.isEmpty, markedRange: editor.markedRange, rangeOnly: $rangeOnly
            )
        } footer: {
            if editor.markedRange != nil { Text("Export.MarkedRange.NotKept") }
        }
    }

    private var timelineOptions: some View {
        Section {
            Picker("Export.Format", selection: $timelineFormat) {
                ForEach(TimelineFormat.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
        } footer: {
            Text(timelineFormat.footer)
        }
    }

    private func start() async {
        Self.lastKind = kind
        switch kind {
        case .video:
            isCheckingExport = true
            let omission = await editor.exportOmissionMessage(range: rangeOnly ? editor.markedRange : nil)
            isCheckingExport = false
            if let omission { videoOmission = omission } else { await startVideo() }
        case .timeline: await startTimeline()
        }
    }

    private func startVideo() async {
        let delivery: ExportJob.Delivery
        switch destination {
        case .files:
            delivery = .hold
        case .photos:
            // Asked now, while the user is here to answer.
            guard await PhotoLibrary.requestAccess() else {
                isShowingPhotosDenied = true
                return
            }
            delivery = .deliver { url in try await PhotoLibrary.saveVideo(at: url) }
        }
        Self.lastSettings = settings
        queue.enqueue(title: title, settings: settings, delivery: delivery, makeSource: editor.makeRenderSource(range: rangeOnly ? editor.markedRange : nil))
        // On to the queue, which brings up the Files exporter once it's rendered.
        path = [.exports]
    }

    private func startTimeline() async {
        Self.lastTimelineFormat = timelineFormat
        isCheckingExport = true
        defer { isCheckingExport = false }
        do {
            let file = try ProjectEditor.temporaryTimelineFile(named: title, format: timelineFormat)
            timelineFile = file
            timelineReport = try await editor.writeTimeline(as: timelineFormat, named: title, to: file)
            isShowingTimelineMover = true
        } catch {
            discardTimelineFile()
            timelineFailure = error.localizedDescription
        }
    }

    private func discardTimelineFile() {
        if let timelineFile { try? FileManager.default.removeItem(at: timelineFile.deletingLastPathComponent()) }
        timelineFile = nil
    }

    private var isShowingTimelineFailure: Binding<Bool> {
        Binding { timelineFailure != nil } set: { if !$0 { timelineFailure = nil } }
    }

    private var isShowingVideoOmission: Binding<Bool> {
        Binding { videoOmission != nil } set: { if !$0 { videoOmission = nil } }
    }
}
