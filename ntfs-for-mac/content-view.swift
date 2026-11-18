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
            .background(palette.background.color)
        }
        .safeAreaInset(edge: .bottom) { TransferPanel() }
        .overlay { if let message = model.busyMessage { BusyOverlay(message: message) } }
        .animation(.easeOut(duration: 0.15), value: model.busyMessage)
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

struct BusyOverlay: View {
    var message: String
    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.08)).ignoresSafeArea()
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout.weight(.medium))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .glassEffect(.regular, in: Capsule())
        }
        .transition(.opacity)
    }
}
