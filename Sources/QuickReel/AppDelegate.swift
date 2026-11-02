import AppKit
import Carbon
import QuickReelCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let prefs = Preferences()
    let catalog = DeviceCatalog()
    private(set) lazy var library = RecordingLibrary(prefs: prefs)
    private(set) lazy var controller = RecorderController(prefs: prefs, catalog: catalog, library: library)
    private var mainWindow: NSWindow?
    private var statusBar: StatusBarController?
    private var autoTest: AutoTest?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMainMenu()
        Log.info("QuickReel launched (screen permission: \(CGPreflightScreenCaptureAccess()))")
        statusBar = StatusBarController(controller: controller) { [weak self] in self?.showMainWindow() }

        let modifiers = optionKey | shiftKey
        HotKeys.shared.register(keyCode: kVK_ANSI_R, modifiers: modifiers) { [weak self] in
            self?.controller.toggleRecording()
        }
        HotKeys.shared.register(keyCode: kVK_ANSI_P, modifiers: modifiers) { [weak self] in
            self?.controller.togglePause()
        }

        if let test = AutoTest(arguments: CommandLine.arguments) {
            autoTest = test
            showMainWindow()
            test.run(controller: controller)
            return
        }
        showMainWindow()
        controller.requestMissingPermissions()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.isRecording else { return .terminateNow }
        controller.finishForTermination { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func showMainWindow() {
        if mainWindow == nil {
            let view = ControlPanelView(prefs: prefs, catalog: catalog, controller: controller, library: library)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "QuickReel"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("QuickReelMain")
            mainWindow = window
        }
        catalog.refresh()
        library.refresh()
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        controller.panelVisible = true
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow { controller.panelVisible = false }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow { controller.panelVisible = false }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow { controller.panelVisible = true }
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About QuickReel", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(ClosureMenuItem("Show QuickReel", key: "0", modifiers: .command) { [weak self] in self?.showMainWindow() })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide QuickReel", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit QuickReel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let recordItem = NSMenuItem()
        let recordMenu = NSMenu(title: "Record")
        recordMenu.addItem(ClosureMenuItem("Start / Stop Recording", key: "r", modifiers: [.option, .shift]) { [weak self] in
            self?.controller.toggleRecording()
        })
        recordMenu.addItem(ClosureMenuItem("Pause / Resume", key: "p", modifiers: [.option, .shift]) { [weak self] in
            self?.controller.togglePause()
        })
        recordMenu.addItem(.separator())
        recordMenu.addItem(ClosureMenuItem("Open Recordings Folder") { [weak self] in
            guard let self else { return }
            self.library.open(self.library.folder)
        })
        recordItem.submenu = recordMenu
        main.addItem(recordItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}
