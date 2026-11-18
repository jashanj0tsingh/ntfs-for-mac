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
            guard let model else { return .terminateNow }
            model.cancelAllTransfers()
            if model.transfersHaveStopped {
                model.shutdown()
                return .terminateNow
            }
            // AppKit now spins a nested loop in modal-panel mode; the main queue may not drain, so poll
            // thread-safe progress from a run-loop timer instead of awaiting main-actor work.
            let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
                let done = MainActor.assumeIsolated { () -> Bool in
                    guard model.transfersHaveStopped else { return false }
                    model.shutdown()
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

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Folder") { if let browser { Task { await browser.createFolder() } } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser?.isWritable != true)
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
}
