import SwiftUI
import Combine
import NTFSCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            Group {
                if let drive = model.selectedDrive {
                    DriveDetailView(drive: drive).id(drive.id + (model.isWriting(drive) ? "#rw" : "#ro"))
                } else {
                    ContentUnavailableView("No drive selected", systemImage: "externaldrive",
                                           description: Text("Connect a USB drive. It shows up here automatically."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // fill the detail area so the background has no seams
            .background(palette.background.color)
        }
        .safeAreaInset(edge: .bottom) { TransferPanel() }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .focusedSceneValue(\.appModel, model)
        .task { await model.refresh() }
        .onReceive(volumeEvents) { _ in Task { await model.refresh() } }
    }

    /// Drives coming and going, debounced.
    private var volumeEvents: AnyPublisher<Void, Never> {
        let center = NSWorkspace.shared.notificationCenter
        return Publishers.MergeMany([NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification]
            .map { center.publisher(for: $0) })
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}
