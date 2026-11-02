import AVFoundation
import QuickReelCore
import SwiftUI

struct ControlPanelView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var catalog: DeviceCatalog
    @ObservedObject var controller: RecorderController
    @ObservedObject var library: RecordingLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !controller.screenPermission { permissionBanner }
            if let error = controller.errorMessage { errorBanner(error) }
            card { sources }
            card { quickRecord }
            card { quality }
            recordButton
            recents
            footer
        }
        .padding(16)
        .frame(width: 390)
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(LinearGradient(
                    colors: [Color(red: 0.42, green: 0.27, blue: 0.98), Color(red: 0.22, green: 0.12, blue: 0.62)],
                    startPoint: .top, endPoint: .bottom))
                Circle().fill(Color(red: 1, green: 0.3, blue: 0.37)).frame(width: 13, height: 13)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("QuickReel").font(.system(size: 16, weight: .bold))
                Text("Screen, camera & audio recorder").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Screen Recording permission needed", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
            Text("Turn on QuickReel in Privacy & Security › Screen & System Audio Recording, then relaunch. This also covers system audio.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Request Access") { controller.requestScreenPermission() }
                Button("Open Settings") { controller.openScreenRecordingSettings() }
                Button("Relaunch") { controller.relaunch() }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { controller.errorMessage = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).font(.caption)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.1)))
    }

    private var sources: some View {
        VStack(spacing: 10) {
            row("display", "Screen") {
                Picker("", selection: $prefs.displayID) {
                    ForEach(catalog.displays) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            row("video", "Camera") {
                Picker("", selection: $prefs.cameraID) {
                    Text("No camera").tag("")
                    ForEach(catalog.cameras) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            row("mic", "Microphone") {
                Picker("", selection: $prefs.micID) {
                    Text("No microphone").tag("")
                    ForEach(catalog.microphones) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            row("speaker.wave.2", "System audio") {
                HStack {
                    Text(prefs.systemAudio ? "Recording computer sound" : "Off")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("", isOn: $prefs.systemAudio).toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
        }
    }

    private var quickRecord: some View {
        Toggle(isOn: $prefs.quickRecord) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.fill").foregroundStyle(.yellow)
                    Text("Quick Record").font(.system(size: 13, weight: .semibold))
                }
                Text(prefs.quickRecord
                     ? "Saves straight to your folder while you record. When you stop, the MP4 is ready to upload — no export or rendering."
                     : "After you stop, a review window opens where you can trim before saving.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    private var quality: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("sparkles.tv", "Quality") {
                Picker("", selection: $prefs.resolution) {
                    ForEach(ResolutionPreset.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            row("speedometer", "Frame rate") {
                Picker("", selection: $prefs.fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            HStack(spacing: 16) {
                Toggle("Highlight clicks", isOn: $prefs.showClicks)
                Toggle("3 s countdown", isOn: $prefs.countdown)
                Toggle("Mirror cam", isOn: $prefs.mirrorCamera)
            }
            .toggleStyle(.checkbox)
            .font(.caption)
        }
    }

    private var recordButton: some View {
        Button { controller.toggleRecording() } label: {
            HStack(spacing: 10) {
                Image(systemName: buttonSymbol).font(.system(size: 15, weight: .bold))
                Text(buttonTitle).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("⌥⇧R").font(.system(size: 11, weight: .medium)).opacity(0.75)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(buttonColor))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(controller.phase == .starting || controller.phase == .finishing)
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Open folder") { library.open(library.folder) }
                    .buttonStyle(.link).font(.caption)
            }
            if library.items.isEmpty {
                Text("Your recordings will show up here. Drag one straight into an upload page.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(library.items.prefix(4)) { item in
                    RecordingRow(item: item, library: library,
                                 isRecording: item.url == controller.currentRecordingURL)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text(library.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer()
            Button("Change…") { library.chooseFolder() }.buttonStyle(.link)
        }
        .font(.caption)
    }

    // MARK: Helpers

    private var buttonTitle: String {
        switch controller.phase {
        case .idle: return prefs.quickRecord ? "Start Quick Record" : "Start Recording"
        case .countdown: return "Cancel Countdown"
        case .starting: return "Starting…"
        case .recording, .paused: return "Stop · \(Format.duration(controller.elapsed))"
        case .finishing: return "Saving…"
        }
    }

    private var buttonSymbol: String {
        switch controller.phase {
        case .recording, .paused: return "stop.fill"
        case .countdown: return "xmark"
        default: return "record.circle"
        }
    }

    private var buttonColor: Color {
        switch controller.phase {
        case .recording, .paused: return Color(white: 0.2)
        default: return Color(red: 0.93, green: 0.23, blue: 0.3)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
    }

    private func row<Content: View>(_ symbol: String, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(title).font(.system(size: 12)).frame(width: 88, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct RecordingRow: View {
    let item: RecordingItem
    let library: RecordingLibrary
    let isRecording: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isRecording ? "record.circle.fill" : "film")
                .foregroundStyle(isRecording ? .red : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if hovering && !isRecording {
                Button { library.copyToPasteboard(item.url) } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy file (paste into Slack, Mail, Drive…)")
                Button { library.reveal(item.url) } label: { Image(systemName: "folder") }
                    .help("Show in Finder")
                Button { library.trash(item.url) } label: { Image(systemName: "trash") }
                    .help("Move to Trash")
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { library.open(item.url) }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .help("Double-click to play · drag into a browser to upload")
    }

    private var detail: String {
        if isRecording { return "Recording… saved as you go · \(Format.size(item.size))" }
        let duration = item.duration.map(Format.duration) ?? "–:––"
        return "\(duration) · \(Format.size(item.size)) · \(Format.relative.localizedString(for: item.date, relativeTo: Date()))"
    }
}
