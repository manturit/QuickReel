import AppKit
import Carbon
import Combine

/// Global keyboard shortcuts that work while another app is in front.
final class HotKeys {
    static let shared = HotKeys()
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var installed = false

    func register(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        installIfNeeded()
        let id = UInt32(handlers.count + 1)
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x5152_4C31), id: id) // 'QRL1'
        if RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
           let ref {
            refs.append(ref)
        }
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { HotKeys.shared.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func fire() { handler() }
}

/// Menu bar icon: shows the timer while recording and offers quick actions.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controller: RecorderController
    private let showPanel: () -> Void
    private var bag = Set<AnyCancellable>()

    init(controller: RecorderController, showPanel: @escaping () -> Void) {
        self.controller = controller
        self.showPanel = showPanel
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        controller.$phase.combineLatest(controller.$elapsed)
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, elapsed in self?.update(phase: phase, elapsed: elapsed) }
            .store(in: &bag)
    }

    private func update(phase: RecorderController.Phase, elapsed: TimeInterval) {
        guard let button = item.button else { return }
        switch phase {
        case .recording, .paused:
            let symbol = phase == .paused ? "pause.circle.fill" : "record.circle.fill"
            let config = NSImage.SymbolConfiguration(paletteColors: [phase == .paused ? .systemOrange : .systemRed])
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Recording")?
                .withSymbolConfiguration(config)
            button.title = " " + Format.duration(elapsed)
        default:
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "QuickReel")
            button.title = ""
        }
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let c = controller
        switch c.phase {
        case .recording, .paused:
            menu.addItem(ClosureMenuItem("Stop and Save  ⌥⇧R") { c.stopRecording() })
            menu.addItem(ClosureMenuItem(c.phase == .paused ? "Resume  ⌥⇧P" : "Pause  ⌥⇧P") { c.togglePause() })
            menu.addItem(ClosureMenuItem("Restart") { c.restartRecording() })
            menu.addItem(ClosureMenuItem("Discard") { c.discardRecording() })
        case .idle:
            menu.addItem(ClosureMenuItem("Start Recording  ⌥⇧R") { c.startRecording() })
            let quick = ClosureMenuItem("Quick Record (save while recording)") { c.prefs.quickRecord.toggle() }
            quick.state = c.prefs.quickRecord ? .on : .off
            menu.addItem(quick)
        default:
            menu.addItem(NSMenuItem(title: "Working…", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Open QuickReel…") { [weak self] in self?.showPanel() })
        menu.addItem(ClosureMenuItem("Open Recordings Folder") { c.library.open(c.library.folder) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Quit QuickReel", key: "q", modifiers: .command) { NSApp.terminate(nil) })
    }
}
