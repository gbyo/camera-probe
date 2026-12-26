import CameraProbeKit
import SwiftUI
import UniformTypeIdentifiers

/// Camera makers' apps often open by themselves and lock the camera, so nothing else can reach it.
private struct BusyAppNote: View {
    private static let makers = ["com.canon.", "com.nikon.", "com.sony.", "com.fujifilm.", "com.captureone.", "com.phaseone."]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let names = Set(NSWorkspace.shared.runningApplications.filter { app in
                app.activationPolicy != .prohibited
                    && Self.makers.contains { app.bundleIdentifier?.lowercased().hasPrefix($0) == true }
            }.compactMap(\.localizedName)).sorted()
            if !names.isEmpty {
                Label("\(names.formatted()) is open and may be holding the camera. Quit it, then reconnect the camera.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
    }
}

struct ContentView: View {
    @Environment(CameraStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            List(store.items, selection: $store.selection) { item in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1)
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } icon: { Image(systemName: item.symbol) }
                .padding(.vertical, 3)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            if let item = store.selected {
                CameraView(item: item).id(item.id)
            } else {
                ContentUnavailableView {
                    Label("No Camera Connected", systemImage: "camera.badge.ellipsis")
                } description: {
                    Text("Turn the camera's Wi-Fi off, connect it with a USB data cable and switch it on. You can also drop in an original photo.")
                } actions: { BusyAppNote() }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let photos = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
            store.addPhotos(photos)
            return !photos.isEmpty
        }
    }
}

struct ReportFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct CameraView: View {
    @Environment(CameraStore.self) private var store
    let item: CameraItem
    @State private var exporting: ReportFile?

    var body: some View {
        @Bindable var store = store
        Group {
            if let report = item.report {
                ReportView(report: report)
            } else if case .failed(let message) = item.state {
                ContentUnavailableView {
                    Label("Couldn't Read This Camera", systemImage: "exclamationmark.triangle")
                } description: { Text(message) } actions: {
                    BusyAppNote()
                    Button("Try Again") { store.read(item) }.buttonStyle(.glassProminent)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView(item.subtitle)
                    if case .usb = item.source {
                        Text("A full card can take a few minutes. To skip the wait, switch the camera off, take the card out and connect again.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                        BusyAppNote()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(item.title)
        .navigationSubtitle(store.isDemo ? "Simulated camera" : item.report.map { "Read \($0.date.formatted(date: .omitted, time: .shortened))" } ?? "")
        .toolbar {
            ToolbarItem {
                Toggle("Deep Read", systemImage: "waveform.path.ecg.magnifyingglass", isOn: $store.deepRead)
                    .help("Also ask Canon cameras for every setting they support, such as error and lens history")
            }
            ToolbarItem {
                Button("Read Again", systemImage: "arrow.clockwise") { store.read(item) }
                    .disabled(item.isReading)
                    .help("Read the camera again")
            }
            ToolbarItem {
                Button("Export", systemImage: "square.and.arrow.up") {
                    exporting = (try? item.report?.json()).map(ReportFile.init)
                }
                .disabled(item.report == nil)
                .help("Save everything as a JSON file. It includes the serial number.")
            }
        }
        .fileExporter(isPresented: Binding { exporting != nil } set: { if !$0 { exporting = nil } },
                      document: exporting, contentType: .json, defaultFilename: "\(item.title) report") { _ in }
    }
}
