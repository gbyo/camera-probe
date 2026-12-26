import SwiftUI

@main
struct CameraProbeApp: App {
    @State private var store = CameraStore()

    var body: some Scene {
        Window("Camera Probe", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 820, minHeight: 540)
                .task { store.start() }
        }
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Read Camera Again") { store.selected.map(store.read) }
                    .keyboardShortcut("r")
                    .disabled(store.selected == nil)
            }
        }
    }
}
