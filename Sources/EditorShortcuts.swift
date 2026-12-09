import AppKit
import SwiftUI

enum ShortcutAction: Equatable {
    enum EQBand: Equatable { case low, mid, high }

    case workspace
    case seekEndpoint(forward: Bool)
    case seekBoundary(forward: Bool, markersOnly: Bool)
    case zoom(factor: Double)
    case mark, split, play, syncTempo, toggleKeyLock, setDownbeat, toggleFX
    case beatJump(forward: Bool)
    case tempoStep(forward: Bool)
    case gainStep(forward: Bool)
    case eqStep(band: EQBand, forward: Bool)
    case cue(slot: Int, set: Bool)

    fileprivate var allowsRepeating: Bool {
        switch self {
        case .seekBoundary, .zoom, .beatJump, .tempoStep, .gainStep, .eqStep: true
        default: false
        }
    }
}

enum ShortcutProfile: String, CaseIterable {
    case beatBlocks, audition, djay

    func action(for key: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                editingTimeline: Bool) -> ShortcutAction? {
        let modifiers = modifiers.intersection([.command, .shift, .option, .control])
        switch self {
        case .beatBlocks: return nil
        case .audition:
            return auditionAction(for: key, keyCode: keyCode, modifiers: modifiers, editingTimeline: editingTimeline)
        case .djay:
            return djayAction(for: key, keyCode: keyCode, modifiers: modifiers, editingTimeline: editingTimeline)
        }
    }

    private func auditionAction(for key: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                                editingTimeline: Bool) -> ShortcutAction? {
        if modifiers.isEmpty {
            switch keyCode {
            case 115: return .seekEndpoint(forward: false) // Home
            case 119: return .seekEndpoint(forward: true)  // End
            case 67: return .mark                         // Keypad multiply
            default: break
            }
            switch key {
            case "1": return .workspace
            case "=": return .zoom(factor: TimelineZoom.buttonFactor)
            case "-": return .zoom(factor: 1 / TimelineZoom.buttonFactor)
            case "m", "*": return .mark
            default: return nil
            }
        }
        if modifiers == .shift, key == "*" || keyCode == 28 { return .mark }
        if modifiers == .command || modifiers == [.command, .option] {
            let markersOnly = modifiers.contains(.option)
            switch keyCode {
            case 123: return .seekBoundary(forward: false, markersOnly: markersOnly)
            case 124: return .seekBoundary(forward: true, markersOnly: markersOnly)
            default: break
            }
            if !markersOnly, editingTimeline, key == "k" { return .split }
        }
        return nil
    }

    private func djayAction(for key: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                             editingTimeline: Bool) -> ShortcutAction? {
        if !editingTimeline, modifiers.isEmpty || modifiers == .option,
           let key, let slot = ["q", "w", "e", "r", "t"].firstIndex(of: key) {
            return .cue(slot: slot, set: modifiers == .option)
        }
        if modifiers.isEmpty {
            switch key {
            case "1": return .play
            case "2": return .syncTempo
            case "3": return .beatJump(forward: false)
            case "4": return .beatJump(forward: true)
            case "5": return .toggleFX
            default: return nil
            }
        }
        if modifiers == .option, key == "2" { return .setDownbeat }
        if modifiers == .command {
            if key == "=" || key == "+" || keyCode == 69 { return .zoom(factor: TimelineZoom.buttonFactor) }
            if key == "-" || keyCode == 78 { return .zoom(factor: 1 / TimelineZoom.buttonFactor) }
        }
        if modifiers == [.command, .shift], key == "+" || keyCode == 24 {
            return .zoom(factor: TimelineZoom.buttonFactor)
        }
        if modifiers == [.control, .option] {
            switch key {
            case "3": return .tempoStep(forward: false)
            case "4": return .tempoStep(forward: true)
            case "5": return .toggleKeyLock
            default: return nil
            }
        }
        if modifiers == .control {
            switch key {
            case "q": return .gainStep(forward: true)
            case "a": return .gainStep(forward: false)
            case "w": return .eqStep(band: .low, forward: true)
            case "s": return .eqStep(band: .low, forward: false)
            case "e": return .eqStep(band: .mid, forward: true)
            case "d": return .eqStep(band: .mid, forward: false)
            case "r": return .eqStep(band: .high, forward: true)
            case "f": return .eqStep(band: .high, forward: false)
            default: return nil
            }
        }
        return nil
    }
}

extension View {
    @MainActor
    func editorShortcuts(model: SessionModel, editingTimeline: Bool,
                         onSourcePlayback: @escaping () -> Void, onSourceMarker: @escaping () -> Void,
                         onSelectTool: @escaping (TimelineTool) -> Void, onGainLine: @escaping () -> Void,
                         onTimelineZoom: @escaping (Double) -> Void, onToggleWorkspace: @escaping () -> Void,
                         onArrangementPad: ((Int) -> Void)? = nil,
                         onTapTempo: (() -> Void)? = nil,
                         onOptionChange: @escaping (Bool) -> Void = { _ in },
                         loopPlaybackShortcutEnabled: Bool = true,
                         profile: ShortcutProfile = .beatBlocks,
                         onProfileAction: @escaping (ShortcutAction) -> Bool = { _ in false }) -> some View {
        background(alignment: .topLeading) {
            EditorKeyHandler(model: model, editingTimeline: editingTimeline,
                             onSourcePlayback: onSourcePlayback, onSourceMarker: onSourceMarker,
                             onSelectTool: onSelectTool, onGainLine: onGainLine,
                             onTimelineZoom: onTimelineZoom, onToggleWorkspace: onToggleWorkspace,
                             onArrangementPad: onArrangementPad, onTapTempo: onTapTempo,
                             onOptionChange: onOptionChange,
                             loopPlaybackShortcutEnabled: loopPlaybackShortcutEnabled,
                             profile: profile, onProfileAction: onProfileAction)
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
    let onArrangementPad: ((Int) -> Void)?
    let onTapTempo: (() -> Void)?
    let onOptionChange: (Bool) -> Void
    let loopPlaybackShortcutEnabled: Bool
    let profile: ShortcutProfile
    let onProfileAction: (ShortcutAction) -> Bool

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
        nsView.onArrangementPad = onArrangementPad
        nsView.onTapTempo = onTapTempo
        nsView.onOptionChange = onOptionChange
        nsView.loopPlaybackShortcutEnabled = loopPlaybackShortcutEnabled
        nsView.profile = profile
        nsView.onProfileAction = onProfileAction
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
    var onArrangementPad: ((Int) -> Void)?
    var onTapTempo: (() -> Void)?
    var onOptionChange: (Bool) -> Void = { _ in }
    var loopPlaybackShortcutEnabled = true
    var profile: ShortcutProfile = .beatBlocks
    var onProfileAction: (ShortcutAction) -> Bool = { _ in false }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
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
        if event.type == .flagsChanged {
            if editingTimeline, window?.isKeyWindow == true {
                onOptionChange(event.modifierFlags.contains(.option))
            }
            return event
        }
        guard let model, let window, event.window === window, window.isKeyWindow, window.isMainWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              model.error == nil, model.busy == nil else { return event }

        if let responder = window.firstResponder,
           responder is NSText || responder is NSTextField || responder is NSTextInputClient {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = shortcutCharacter(event)
        if event.keyCode == 48, modifiers.isEmpty, !event.modifierFlags.contains(.function), let onTapTempo {
            if !event.isARepeat { onTapTempo() }
            return nil
        }
        if modifiers.isEmpty, let onArrangementPad, let key, let index = ArrangementPadShortcut.index(for: key) {
            if !event.isARepeat { onArrangementPad(index) }
            return nil
        }
        if let action = profile.action(for: key, keyCode: event.keyCode, modifiers: modifiers,
                                       editingTimeline: editingTimeline) {
            if event.isARepeat && !action.allowsRepeating { return nil }
            if onProfileAction(action) { return nil }
        }
        if modifiers.isEmpty || modifiers == .shift {
            // The keypad plus and Shift–Equal can arrive with different character payloads.
            if key == "+" || key == "=" || event.keyCode == 69 || (modifiers == .shift && event.keyCode == 24) {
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
            case "l" where loopPlaybackShortcutEnabled:
                if !event.isARepeat { model.toggleLoopPlayback() }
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
           character.utf8.count == 1, let byte = character.utf8.first, (32...126).contains(byte) {
            return character
        }
        // Outside a text field, input methods such as Zhuyin expose a
        // phonetic character rather than the Latin label on the shortcut key.
        switch event.keyCode {
        case 0: return "a"
        case 1: return "s"
        case 2: return "d"
        case 3: return "f"
        case 6: return "z"
        case 7: return "x"
        case 8: return "c"
        case 9: return "v"
        case 11: return "b"
        case 12: return "q"
        case 13: return "w"
        case 14: return "e"
        case 15: return "r"
        case 17: return "t"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 23: return "5"
        case 24: return "="
        case 27: return "-"
        case 29, 82: return "0"
        case 37: return "l"
        case 40: return "k"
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
