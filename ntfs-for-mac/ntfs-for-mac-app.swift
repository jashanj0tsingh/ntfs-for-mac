import SwiftUI
import NTFSCore

@main
struct NTFSForMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var themes = ThemeStore()

    var body: some Scene {
        Window("NTFS for Mac", id: "main") {
            ContentView()
                .environment(model)
                .environment(themes)
                .themed(themes.theme)
                .frame(minWidth: 860, minHeight: 520)
                .onAppear {
                    delegate.model = model
                    #if DEBUG
                    if let theme = ProcessInfo.processInfo.environment["NTFS_THEME"].flatMap(AppTheme.init(rawValue:)) { themes.theme = theme }
                    if let id = ProcessInfo.processInfo.environment["NTFS_SELECT"] { Task { await model.refresh(); model.selectedDriveID = id } }
                    if let phase = ProcessInfo.processInfo.environment["NTFS_TRANSFER"] { model.showDemoTransfer(phase) }
                    DebugSnapshot.scheduleIfRequested()
                    #endif
                }
        }
        .windowToolbarStyle(.unified)
        .commands { AppCommands(themes: themes) }

        Settings {
            SettingsView()
                .environment(themes)
                .themed(themes.theme)
        }
    }
}

/// Makes quitting safe: copies are cancelled and every NTFS volume is flushed before the app exits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let model, !model.readyToTerminate() else { return .terminateNow }
            // AppKit now spins a nested loop in modal-panel mode; the main queue may not drain, so poll
            // from a run-loop timer instead of awaiting main-actor work.
            let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
                let done = MainActor.assumeIsolated { () -> Bool in
                    guard model.readyToTerminate() else { return false }
                    sender.reply(toApplicationShouldTerminate: true)
                    return true
                }
                if done { timer.invalidate() }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            RunLoop.main.add(timer, forMode: .default)
            return .terminateLater
        }
    }
}

struct AppCommands: Commands {
    @Bindable var themes: ThemeStore
    @FocusedValue(\.browser) private var browser
    @FocusedValue(\.appModel) private var model
    @FocusedValue(\.inspectorShown) private var inspectorShown
    @FocusedValue(\.quickLook) private var quickLook
    @AppStorage("folderViewStyle") private var style: FolderViewStyle = .list

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Folder") { if let browser { Task { await browser.createFolder() } } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser?.isWritable != true)
            Button("Rename…") { browser?.beginRename() }
                .disabled(browser?.canRename != true)
            Button(BrowserView.compressTitle(browser?.selectedItems ?? [])) {
                if let browser { model?.compress(browser.selectedItems, in: browser) }
            }
            .disabled(browser?.canCompress != true || model == nil)
            Divider()
            Button("Quick Look") { quickLook?.run() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(quickLook == nil)
            Button(inspectorShown?.wrappedValue == true ? "Hide Inspector" : "Show Inspector") {
                inspectorShown?.wrappedValue.toggle()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(inspectorShown == nil)
            // Every toolbar action is in the menu bar too (Apple HIG).
            if let model, let drive = model.selectedDrive, drive.kind == .external {
                Divider()
                if model.isWriting(drive) || drive.needsWriteEnable {
                    Button(model.isWriting(drive) ? "Finish Writing" : "Enable Writing") {
                        Task { model.isWriting(drive) ? await model.finishWriting(drive) : await model.enableWriting(drive) }
                    }
                    .disabled(model.activity(for: drive) != .idle)
                }
                Button("Eject “\(drive.name)”") { Task { await model.eject(drive) } }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.activity(for: drive) != .idle)
            }
        }
        CommandGroup(before: .toolbar) {
            ForEach(FolderViewStyle.allCases) { option in
                Toggle(option.title, isOn: Binding(get: { style == option }, set: { if $0 { style = option } }))
                    .keyboardShortcut(option.shortcut, modifiers: .command)
            }
            Divider()
        }
        CommandGroup(after: .toolbar) {
            Picker("Theme", selection: $themes.theme) {
                ForEach(AppTheme.allCases) { Text($0.displayName).tag($0) }
            }
            Divider()
            Button("Refresh") {
                if let browser { Task { await browser.reload() } }
                if let model { Task { await model.refresh() } }
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        CommandMenu("Go") {
            Button("Back") { if let browser { Task { await browser.goBack() } } }
                .keyboardShortcut("[", modifiers: .command).disabled(browser?.canGoBack != true)
            Button("Forward") { if let browser { Task { await browser.goForward() } } }
                .keyboardShortcut("]", modifiers: .command).disabled(browser?.canGoForward != true)
            Button("Enclosing Folder") { if let browser { Task { await browser.goUp() } } }
                .keyboardShortcut(.upArrow, modifiers: .command).disabled(browser?.canGoUp != true)
        }
    }
}

extension FocusedValues {
    @Entry var browser: BrowserModel?
    @Entry var appModel: AppModel?
    @Entry var inspectorShown: Binding<Bool>?
    @Entry var quickLook: QuickLookAction?
}

/// Quick Look on the selected file, for the menu bar. Compares by file only.
struct QuickLookAction: Equatable {
    let item: FileItem
    let run: () -> Void
    static func == (a: Self, b: Self) -> Bool { a.item == b.item }
}
