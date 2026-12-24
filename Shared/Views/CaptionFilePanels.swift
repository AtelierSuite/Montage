import MontageEngine
import MontageFormats
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Puts up the panels for reading captions from a file, writing them to
    /// one and making them from speech, when the editor's timeline asks for them.
    func captionFiles(editor: ProjectEditor) -> some View {
        // Apart from the view, whose own file importers these would replace.
        background { CaptionFilePanels(editor: editor) }
    }
}

private struct CaptionFilePanels: View {
    let editor: ProjectEditor
    @State private var failure: String?

    var body: some View {
        Color.clear
            .fileImporter(isPresented: isAsking(for: .read), allowedContentTypes: CaptionFile.contentTypes) { result in
                do {
                    try editor.importCaptions(from: result.get())
                } catch {
                    failure = error.localizedDescription
                }
            }
            .background {
                Color.clear
                    .fileExporter(
                        isPresented: isWriting, document: document, contentType: written.contentType,
                        defaultFilename: String(localized: "Timeline.Captions")
                    ) { result in
                        if case .failure(let error) = result { failure = error.localizedDescription }
                    }
            }
            .sheet(isPresented: isAsking(for: .generate)) {
                CaptionGenerationView().environment(editor)
            }
            .alert("Captions.Failed", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }, presenting: failure) { _ in
                Button("ProjectImport.Failed.OK") {}
            } message: {
                Text(verbatim: $0)
            }
    }

    private var written: CaptionFile {
        if case .write(let file) = editor.timeline.captionFileRequest { file } else { .srt }
    }

    private var isWriting: Binding<Bool> {
        Binding {
            if case .write = editor.timeline.captionFileRequest { true } else { false }
        } set: { if !$0 { editor.timeline.captionFileRequest = nil } }
    }

    private var document: CaptionDocument? {
        isWriting.wrappedValue ? CaptionDocument(data: written.write(editor.project.captions.captions)) : nil
    }

    private func isAsking(for request: CaptionFileRequest) -> Binding<Bool> {
        Binding { editor.timeline.captionFileRequest == request } set: {
            if !$0, editor.timeline.captionFileRequest == request { editor.timeline.captionFileRequest = nil }
        }
    }
}

private struct CaptionDocument: FileDocument {
    static let readableContentTypes = CaptionFile.contentTypes
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
