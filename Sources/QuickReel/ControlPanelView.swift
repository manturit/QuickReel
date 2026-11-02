import AVFoundation
import QuickReelCore
import SwiftUI

struct ControlPanelView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var catalog: DeviceCatalog
    @ObservedObject var controller: RecorderController
    @ObservedObject var library: RecordingLibrary
    @ObservedObject var mic: MicLevelMonitor
    @AppStorage("optionsExpanded") private var optionsExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Reports the natural content height so the window can match it exactly.
    var onContentHeight: (CGFloat) -> Void = { _ in }

    var body: some View {
        // Scrolls only when the panel is taller than the screen (small displays, Options open).
        ScrollView(.vertical) {
            content.background(GeometryReader { proxy in
                Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
            })
        }
        .onPreferenceChange(ContentHeightKey.self) { onContentHeight($0) }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 400)
            .font(TypeScale.body)
            .foregroundStyle(Theme.textPrimary)
            .tint(Theme.accent)
            .background(Theme.surface.ignoresSafeArea())
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            header
            if !controller.screenPermission { permissionBanner }
            if let error = controller.errorMessage { errorBanner(error) }
            section("Sources") { sources }
            modeSection
            optionsSection
            recordButton
            recents
            footer
        }
        .padding(.horizontal, Space.lg + 2)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.lg)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Space.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Theme.accent)
                Image(systemName: "record.circle").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("QuickReel").font(TypeScale.display).accessibilityAddTraits(.isHeader)
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(statusText).font(TypeScale.footnote).foregroundStyle(Theme.textSecondary).monospacedDigit()
                }
            }
            Spacer()
            Button { library.open(library.folder) } label: {
                Image(systemName: "folder").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(IconButtonStyle())
            .help("Open recordings folder")
            .accessibilityLabel("Open recordings folder")
        }
    }

    private var statusText: String {
        switch controller.phase {
        case .idle: return "Ready to record"
        case .countdown: return "Starting in a moment…"
        case .starting: return "Starting…"
        case .recording: return "Recording · \(Format.duration(controller.elapsed))"
        case .paused: return "Paused · \(Format.duration(controller.elapsed))"
        case .finishing: return "Saving…"
        }
    }

    private var statusColor: Color {
        switch controller.phase {
        case .recording: return Theme.record
        case .paused: return Theme.paused
        case .idle: return controller.screenPermission ? Theme.success : Theme.warning
        default: return Theme.textSecondary
        }
    }

    // MARK: Banners

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Label("Screen Recording is off", systemImage: "exclamationmark.triangle.fill")
                .font(TypeScale.headline)
                .foregroundStyle(Theme.warning)
            Text("Turn on QuickReel in System Settings › Privacy & Security › Screen & System Audio Recording, then relaunch. This also allows system audio.")
                .font(TypeScale.footnote)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.sm) {
                Button("Open System Settings") { controller.openScreenRecordingSettings() }
                    .buttonStyle(.borderedProminent)
                Button("Relaunch") { controller.relaunch() }
                Button("Ask Again") { controller.requestScreenPermission() }
            }
            .controlSize(.small)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.md).fill(Theme.warning.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Theme.warning.opacity(0.35)))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
            Text(message).font(TypeScale.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { controller.errorMessage = nil } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(IconButtonStyle(size: 24))
            .accessibilityLabel("Dismiss message")
        }
        .padding(Space.md)
        .background(RoundedRectangle(cornerRadius: Radius.md).fill(Theme.danger.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Theme.danger.opacity(0.3)))
        .accessibilityElement(children: .contain)
    }

    // MARK: Sources

    private var sources: some View {
        VStack(alignment: .leading, spacing: 0) {
            SourceRow(symbol: "display", title: "Screen") {
                Picker("Screen", selection: $prefs.displayID) {
                    ForEach(catalog.displays) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            Divider().padding(.leading, sourceRowInset)
            SourceRow(symbol: "video", title: "Camera") {
                Picker("Camera", selection: $prefs.cameraID) {
                    Text("No camera").tag("")
                    ForEach(catalog.cameras) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            if !prefs.cameraID.isEmpty {
                Group {
                    if isDenied(controller.cameraAccess) {
                        AccessWarning(text: "Camera access is off") { controller.openPrivacySettings(for: .video) }
                    } else {
                        HStack(spacing: Space.sm) {
                            Picker("Bubble size", selection: $prefs.bubbleSize) {
                                Text("Small").tag(BubbleSize.small)
                                Text("Medium").tag(BubbleSize.medium)
                                Text("Large").tag(BubbleSize.large)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 190)
                            Spacer(minLength: 0)
                            Toggle("Mirror", isOn: $prefs.mirrorCamera)
                                .toggleStyle(.checkbox)
                                .font(TypeScale.footnote)
                        }
                    }
                }
                .padding(.leading, sourceRowInset)
                .padding(.bottom, Space.sm)
            }
            Divider().padding(.leading, sourceRowInset)
            SourceRow(symbol: "mic", title: "Microphone") {
                Picker("Microphone", selection: $prefs.micID) {
                    Text("No microphone").tag("")
                    ForEach(catalog.microphones) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            if !prefs.micID.isEmpty {
                Group {
                    if isDenied(controller.micAccess) {
                        AccessWarning(text: "Microphone access is off") { controller.openPrivacySettings(for: .audio) }
                    } else {
                        MicMeter(level: mic.level, active: controller.phase == .idle)
                    }
                }
                .padding(.leading, sourceRowInset)
                .padding(.bottom, Space.sm)
            }
            Divider().padding(.leading, sourceRowInset)
            SourceRow(symbol: "speaker.wave.2", title: "Computer sound") {
                HStack {
                    Text(prefs.systemAudio ? "Recorded" : "Off")
                        .font(TypeScale.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityHidden(true)
                    Spacer()
                    Toggle("Record computer sound", isOn: $prefs.systemAudio)
                        .toggleStyle(BrandSwitchStyle())
                        .labelsHidden()
                }
            }
        }
    }

    private func isDenied(_ status: AVAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    // MARK: Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            sectionTitle("When you stop")
            HStack(spacing: Space.sm) {
                ModeCard(symbol: "bolt.fill", title: "Quick Record",
                         detail: "Saves while you record. Ready to upload the moment you stop.",
                         selected: prefs.quickRecord) { select(quick: true) }
                ModeCard(symbol: "scissors", title: "Review & Trim",
                         detail: "Watch the take and trim it before saving.",
                         selected: !prefs.quickRecord) { select(quick: false) }
            }
        }
    }

    private func select(quick: Bool) {
        withAnimation(Motion.animation(Motion.quick, reduceMotion: reduceMotion)) { prefs.quickRecord = quick }
    }

    // MARK: Options (progressive disclosure)

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Button {
                withAnimation(Motion.animation(Motion.standard, reduceMotion: reduceMotion)) { optionsExpanded.toggle() }
            } label: {
                HStack(spacing: Space.sm) {
                    Text("Options").font(TypeScale.headline).foregroundStyle(Theme.textSecondary)
                    Text(optionsSummary).font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .rotationEffect(.degrees(optionsExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Options: \(optionsSummary)")
            .accessibilityValue(optionsExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows quality, frame rate, click highlighting and countdown")

            if optionsExpanded {
                card {
                    VStack(alignment: .leading, spacing: Space.md) {
                        LabeledRow(title: "Quality") {
                            Picker("Quality", selection: $prefs.resolution) {
                                ForEach(ResolutionPreset.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden()
                        }
                        LabeledRow(title: "Frame rate") {
                            Picker("Frame rate", selection: $prefs.fps) {
                                Text("30 fps").tag(30)
                                Text("60 fps").tag(60)
                            }
                            .pickerStyle(.segmented).labelsHidden()
                        }
                        Divider()
                        SwitchRow(title: "Highlight clicks", detail: "Shows a ring where you click", isOn: $prefs.showClicks)
                        SwitchRow(title: "3-second countdown", detail: "Time to get ready before recording starts",
                                  isOn: $prefs.countdown)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var optionsSummary: String {
        "\(prefs.resolution.label) · \(prefs.fps) fps" + (prefs.countdown ? " · countdown" : "")
    }

    // MARK: Record button

    private var recordButton: some View {
        let busy = controller.phase == .starting || controller.phase == .finishing
        let recording = controller.isRecording
        return Button { controller.toggleRecording() } label: {
            HStack(spacing: Space.sm) {
                if busy {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: recording ? "stop.fill" : (controller.phase == .countdown ? "xmark" : "record.circle"))
                        .font(.system(size: 15, weight: .bold))
                        .accessibilityHidden(true)
                }
                Text(buttonTitle).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: Space.sm)
                Keycap(text: "⌥⇧R")
            }
            .padding(.horizontal, Space.lg)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(PrimaryButtonStyle(fill: recording ? Theme.neutralAction : Theme.record,
                                        pressedFill: recording ? Theme.neutralActionPressed : Theme.recordPressed))
        .disabled(busy)
        .accessibilityHint("Keyboard shortcut Option-Shift-R")
    }

    private var buttonTitle: String {
        switch controller.phase {
        case .idle: return prefs.quickRecord ? "Start Quick Record" : "Start Recording"
        case .countdown: return "Cancel Countdown"
        case .starting: return "Starting…"
        case .recording, .paused: return "Stop and Save · \(Format.duration(controller.elapsed))"
        case .finishing: return "Saving…"
        }
    }

    // MARK: Recent recordings

    private var recents: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                sectionTitle("Recent")
                Spacer()
                Button("Show All in Finder") { library.open(library.folder) }
                    .buttonStyle(.link)
                    .font(TypeScale.footnote)
                    .foregroundStyle(Theme.accentText)
            }
            if library.items.isEmpty {
                card {
                    HStack(spacing: Space.md) {
                        Image(systemName: "film.stack").font(.system(size: 20)).foregroundStyle(Theme.textSecondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No recordings yet").font(TypeScale.label)
                            Text("They'll appear here. Drag one straight into any upload page.")
                                .font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    let items = Array(library.items.prefix(3))
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        RecordingRow(item: item, library: library,
                                     isRecording: item.url == controller.currentRecordingURL)
                        if index < items.count - 1 { Divider().padding(.leading, 40) }
                    }
                }
                .padding(Space.xs)
                .background(RoundedRectangle(cornerRadius: Radius.md).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Theme.border))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Space.xs) {
            Text("Saving to")
                .foregroundStyle(Theme.textSecondary)
            Text(library.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .lineLimit(1).truncationMode(.middle)
                .help(library.folder.path)
            Spacer()
            Button("Change…") { library.chooseFolder() }
                .buttonStyle(.link)
                .foregroundStyle(Theme.accentText)
                .accessibilityLabel("Change recordings folder")
        }
        .font(TypeScale.footnote)
    }

    // MARK: Building blocks

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(TypeScale.headline)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            sectionTitle(title)
            card(content: content)
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.md).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Theme.border))
    }
}

// MARK: - Components

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Leading inset that lines sub-rows and dividers up with the row labels (icon 22 + gap 8).
let sourceRowInset: CGFloat = 30

/// Icon + label + control, 40 pt tall.
struct SourceRow<Control: View>: View {

    let symbol: String
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(title).font(TypeScale.label).frame(width: 104, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 40)
    }
}

struct LabeledRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: Space.sm) {
            Text(title).font(TypeScale.label).frame(width: 84, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, Space.xs)
    }
}

struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(TypeScale.label)
                Text(detail).font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
        .toggleStyle(BrandSwitchStyle())
        .padding(.bottom, 2)
    }
}

struct AccessWarning: View {
    let text: String
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).accessibilityHidden(true)
            Text(text).font(TypeScale.footnote)
            Spacer()
            Button("Open Settings", action: openSettings)
                .buttonStyle(.link)
                .font(TypeScale.footnote)
                .foregroundStyle(Theme.accentText)
        }
        .accessibilityElement(children: .combine)
    }
}

struct MicMeter: View {
    let level: Double
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Space.sm) {
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.border)
                Capsule()
                    .fill(level > 0.92 ? Theme.danger : Theme.accent)
                    .scaleEffect(x: max(0.015, level), anchor: .leading)
                    .animation(reduceMotion ? nil : .linear(duration: 0.08), value: level)
            }
            .frame(height: 6)
            Text(hint)
                .font(TypeScale.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 118, alignment: .trailing)
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue(active ? "\(Int(level * 100)) percent" : "Paused while recording")
    }

    private var hint: String {
        guard active else { return "In use" }
        if level > 0.92 { return "Too loud" }
        return level < 0.08 ? "Speak to test" : "Picking up sound"
    }
}

/// One of two mutually exclusive choices, shown as a selectable card.
struct ModeCard: View {
    let symbol: String
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Theme.accentText : Theme.textSecondary)
                        .accessibilityHidden(true)
                    Text(title).font(TypeScale.headline)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Theme.accent : Theme.border)
                        .accessibilityHidden(true)
                }
                Text(detail)
                    .font(TypeScale.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Radius.md)
                .fill(selected ? Theme.selectedFill : (hovering ? Theme.cardHover : Theme.card)))
            .overlay(RoundedRectangle(cornerRadius: Radius.md)
                .strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.md))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct RecordingRow: View {
    let item: RecordingItem
    let library: RecordingLibrary
    let isRecording: Bool
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: isRecording ? "record.circle.fill" : "film")
                .font(.system(size: 14))
                .foregroundStyle(isRecording ? Theme.record : Theme.textSecondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName).font(TypeScale.label).lineLimit(1).truncationMode(.middle)
                Text(detail).font(TypeScale.footnote).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .help(item.url.lastPathComponent)
            Spacer(minLength: Space.xs)
            if !isRecording {
                HStack(spacing: 2) {
                    Button { library.open(item.url) } label: { Image(systemName: "play.fill") }
                        .help("Play").accessibilityLabel("Play \(item.displayName)")
                    Button {
                        library.copyToPasteboard(item.url)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                        .help("Copy file — paste into Slack, Mail, Drive…")
                        .accessibilityLabel(copied ? "Copied" : "Copy file")
                    Button { library.reveal(item.url) } label: { Image(systemName: "folder") }
                        .help("Show in Finder").accessibilityLabel("Show in Finder")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .buttonStyle(IconButtonStyle(size: 28))
            }
        }
        .padding(.horizontal, Space.xs)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Radius.sm).fill(hovering ? Theme.cardHover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .onTapGesture(count: 2) { if !isRecording { library.open(item.url) } }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Play") { library.open(item.url) }
            Button("Show in Finder") { library.reveal(item.url) }
            Button("Copy File") { library.copyToPasteboard(item.url) }
            Divider()
            Button("Move to Trash") { library.trash(item.url) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.displayName), \(detail)")
    }

    private var detail: String {
        if isRecording { return "Recording — saved as you go · \(Format.size(item.size))" }
        let duration = item.duration.map(Format.duration) ?? "–:––"
        let base = "\(duration) · \(Format.size(item.size))"
        // Auto-named rows already show the date as their title.
        return item.hasDefaultName ? base : base + " · " + Format.relative.localizedString(for: item.date, relativeTo: Date())
    }
}
