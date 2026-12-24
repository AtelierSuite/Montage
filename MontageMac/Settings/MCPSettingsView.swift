import AppKit
import SwiftUI

struct MCPSettingsView: View {
    @Bindable var server: MCPServer
    let folders: MCPFolders

    @State private var port = 0
    @State private var hasCopied = false
    @State private var folderError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Mac.Settings.MCP.Enable", isOn: $server.isEnabled)
                Toggle("Mac.Settings.MCP.ReadOnly", isOn: $server.isReadOnly)
            } header: {
                Text("Mac.Settings.MCP")
            } footer: {
                footer("Mac.Settings.MCP.Description")
            }

            Section {
                LabeledContent("Mac.Settings.MCP.Status") { status }
                TextField("Mac.Settings.MCP.Port", value: $port, format: .number.grouping(.never))
                    .onSubmit(changePort)
                LabeledContent("Mac.Settings.MCP.Endpoint") {
                    Text(verbatim: server.endpoint).textSelection(.enabled)
                }
                LabeledContent("Mac.Settings.MCP.Configuration") {
                    Button(hasCopied ? "Mac.Settings.MCP.Copied" : "Mac.Settings.MCP.Copy", action: copy)
                    Button("Mac.Settings.MCP.NewToken") { server.replaceToken() }
                }
            } footer: {
                footer("Mac.Settings.MCP.Configuration.Footer")
            }

            Section {
                ForEach(folders.folders) { folder in
                    HStack {
                        Text(verbatim: folder.id).lineLimit(1).truncationMode(.middle).help(Text(verbatim: folder.id))
                        Spacer()
                        Button("Mac.Settings.MCP.RemoveFolder", systemImage: "minus.circle.fill") { folders.remove(folder) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
                Button("Mac.Settings.MCP.AddFolder", action: addFolder)
                if let folderError { Text(folderError).foregroundStyle(.red) }
            } header: {
                Text("Mac.Settings.MCP.Folders")
            } footer: {
                footer("Mac.Settings.MCP.Folders.Footer")
            }
        }
        .formStyle(.grouped)
        .onAppear { port = Int(server.port) }
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var status: some View {
        switch server.status {
        case .stopped: Text("Mac.Settings.MCP.Status.Off")
        case .starting: Text("Mac.Settings.MCP.Status.Starting")
        case .running: Label("Mac.Settings.MCP.Status.Running", systemImage: "circle.fill").foregroundStyle(.green)
        case .failed(let reason): Text(reason).foregroundStyle(.red)
        }
    }

    private func changePort() {
        if let new = UInt16(exactly: port), new >= 1024 { server.port = new }
        port = Int(server.port)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(server.clientConfiguration, forType: .string)
        hasCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Mac.Settings.MCP.AddFolder.Prompt")
        guard panel.runModal() == .OK else { return }
        do {
            try folders.add(panel.urls)
            folderError = nil
        } catch {
            folderError = error.localizedDescription
        }
    }
}
