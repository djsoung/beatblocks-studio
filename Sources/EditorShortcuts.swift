import AppKit
import SwiftUI

extension View {
    @MainActor
    func editorShortcuts(model: SessionModel, editingTimeline: Bool,
                         onSourcePlayback: @escaping () -> Void, onSourceMarker: @escaping () -> Void,
                         onSelectTool: @escaping (TimelineTool) -> Void, onGainLine: @escaping () -> Void,
                         onTimelineZoom: @escaping (Double) -> Void, onToggleWorkspace: @escaping () -> Void) -> some View {
        background(alignment: .topLeading) {
            EditorKeyHandler(model: model, editingTimeline: editingTimeline,
                             onSourcePlayback: onSourcePlayback, onSourceMarker: onSourceMarker,
                             onSelectTool: onSelectTool, onGainLine: onGainLine,
                             onTimelineZoom: onTimelineZoom, onToggleWorkspace: onToggleWorkspace)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct EditorKeyHandler: NSViewRepresentable {
    let model: SessionModel
    let editingTimeline: Bool
    let onSourcePlayback: () -> Void
    let onSourceMarker: () -> Void
    let onSelectTool: (TimelineTool) -> Void
    let onGainLine: () -> Void
    let onTimelineZoom: (Double) -> Void
    let onToggleWorkspace: () -> Void

    func makeNSView(context: Context) -> KeyMonitorView {
        let view = KeyMonitorView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: KeyMonitorView, context: Context) {
        nsView.model = model
        nsView.editingTimeline = editingTimeline
        nsView.onSourcePlayback = onSourcePlayback
        nsView.onSourceMarker = onSourceMarker
        nsView.onSelectTool = onSelectTool
        nsView.onGainLine = onGainLine
        nsView.onTimelineZoom = onTimelineZoom
        nsView.onToggleWorkspace = onToggleWorkspace
    }

    static func dismantleNSView(_ nsView: KeyMonitorView, coordinator: Void) {
        nsView.stopMonitoring()
    }
}

private final class KeyMonitorView: NSView {
    weak var model: SessionModel?
    var editingTimeline = true
    var onSourcePlayback: () -> Void = {}
    var onSourceMarker: () -> Void = {}
    var onSelectTool: (TimelineTool) -> Void = { _ in }
    var onGainLine: () -> Void = {}
    var onTimelineZoom: (Double) -> Void = { _ in }
    var onToggleWorkspace: () -> Void = {}
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let model, let window, event.window === window, window.isKeyWindow, window.isMainWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              model.error == nil, model.busy == nil else { return event }

        if let responder = window.firstResponder,
           responder is NSText || responder is NSTextField || responder is NSTextInputClient {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = shortcutCharacter(event)
        if editingTimeline, modifiers.isEmpty || modifiers == .shift {
            // The keypad plus and Shift–Equal can arrive with different character payloads.
            if key == "+" || event.keyCode == 69 || (modifiers == .shift && event.keyCode == 24) {
                onTimelineZoom(TimelineZoom.buttonFactor)
                return nil
            }
            if modifiers.isEmpty, key == "-" || event.keyCode == 78 {
                onTimelineZoom(1 / TimelineZoom.buttonFactor)
                return nil
            }
        }
        if modifiers.isEmpty {
            switch event.keyCode {
            case 49 where editingTimeline ? model.session.duration > 0 || model.previewingSource
                                           : model.selectedSource != nil: // Space
                if !event.isARepeat {
                    if editingTimeline { model.togglePlayback() }
                    else { onSourcePlayback() }
                }
                return nil
            case 51, 117: // Backspace and forward delete
                guard editingTimeline, model.selectedClip != nil else { return event }
                if !event.isARepeat { model.removeClip() }
                return nil
            default:
                break
            }
            switch key {
            case "0":
                if !event.isARepeat { onToggleWorkspace() }
                return nil
            case "m":
                if !event.isARepeat {
                    if editingTimeline { model.addMarker() }
                    else { onSourceMarker() }
                }
                return nil
            case "s" where editingTimeline:
                if !event.isARepeat { model.toggleSnap() }
                return nil
            case "e" where editingTimeline:
                if !event.isARepeat { onGainLine() }
                return nil
            default:
                guard editingTimeline, let key, let tool = TimelineTool(rawValue: key) else { return event }
                if !event.isARepeat { onSelectTool(tool) }
                return nil
            }
        }

        if editingTimeline, modifiers == .shift, key == "m" {
            if !event.isARepeat { model.addSessionMarker() }
            return nil
        }
        if modifiers == [.command, .shift], key == "z" {
            if !event.isARepeat { model.redo() }
            return nil
        }
        guard modifiers == .command else { return event }
        switch key {
        case "a" where editingTimeline:
            if !event.isARepeat { selectAllTimelineClips(model) }
        case "z" where model.canUndo:
            if !event.isARepeat { model.undo() }
        case "x" where editingTimeline && model.selectedClip != nil:
            if !event.isARepeat { model.cutClip() }
        case "c" where editingTimeline && model.selectedClip != nil:
            if !event.isARepeat { model.copyClip() }
        case "v" where editingTimeline && model.canPaste:
            if !event.isARepeat { model.pasteClip() }
        default:
            return event
        }
        return nil
    }

    private func shortcutCharacter(_ event: NSEvent) -> String? {
        if let character = event.charactersIgnoringModifiers?.lowercased(),
           character.count == 1, character.first?.isASCII == true {
            return character
        }
        // Outside a text field, input methods such as Zhuyin expose a
        // phonetic character rather than the Latin label on the shortcut key.
        switch event.keyCode {
        case 0: return "a"
        case 1: return "s"
        case 6: return "z"
        case 7: return "x"
        case 8: return "c"
        case 9: return "v"
        case 11: return "b"
        case 12: return "q"
        case 14: return "e"
        case 15: return "r"
        case 27: return "-"
        case 29, 82: return "0"
        case 46: return "m"
        default: return nil
        }
    }
}

@MainActor
func selectAllTimelineClips(_ model: SessionModel) {
    guard model.busy == nil else { return }
    model.selectClips(Set(model.session.tracks.flatMap(\.clips).map(\.id)))
}

struct TimelineMarkers: View {
    let markers: [SessionMarker]
    let scale: Double
    var isSource = false
    var offset: Double = 0
    let onSelect: (SessionMarker) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        let tint: Color = isSource ? .cyan : .yellow
        ZStack(alignment: .topLeading) {
            ForEach(markers.filter { $0.time.isFinite && $0.time >= 0 }) { marker in
                let time = formatTime(marker.time, precise: true)
                Button {
                    onSelect(marker)
                } label: {
                    HStack(spacing: 4) {
                        Rectangle().fill(tint).frame(width: 2, height: 14)
                        Text(marker.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .padding(.trailing, 4)
                    }
                    .padding(.top, 1)
                    .background(isSource ? Color(red: 0.08, green: 0.20, blue: 0.23)
                                         : Color(red: 0.24, green: 0.18, blue: 0.07))
                    .frame(maxWidth: 94, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help("\(marker.title)・\(time)")
                .accessibilityLabel("\(isSource ? "歌曲" : "時間軸")標記 \(marker.title)，\(time)")
                .accessibilityHint("移動播放頭到標記")
                .accessibilityAction(named: "刪除此標記") { onRemove(marker.id) }
                .contextMenu {
                    Button("刪除標記", role: .destructive) { onRemove(marker.id) }
                }
                .offset(x: marker.time * scale + offset, y: 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
