import AppKit
import SwiftUI

struct MasterEffectPanel: View {
    @ObservedObject var model: SessionModel
    var compact = true
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    @State private var effects: [MasterEffect] = []
    @State private var parameters: [MasterEffectParameter] = []
    @State private var draft: [UInt64: Double] = [:]
    @State private var loading = false
    @State private var error: String?
    @State private var openingEditor = false
    @State private var editorError: String?

    var body: some View {
        let selected = model.session.masterEffect
        VStack(alignment: .leading, spacing: 12) {
            Text("Main Out 主輸出效果").font(.headline)
            Picker("Audio Unit", selection: Binding(
                get: { model.session.masterEffect?.id },
                set: { id in
                    if id == nil { model.setMasterEffect(nil) }
                    else if let effect = effects.first(where: { $0.id == id }) { model.setMasterEffect(effect) }
                }
            )) {
                Text("無效果").tag(nil as String?)
                if let selected, !effects.contains(where: { $0.id == selected.id }) {
                    Text(selected.name).tag(Optional(selected.id))
                }
                ForEach(effects) { effect in
                    Text(effect.name).tag(Optional(effect.id))
                }
            }
            .disabled(model.busy != nil)

            if let selected {
                HStack {
                    Toggle("旁通", isOn: Binding(
                        get: { model.session.masterEffect?.bypassed ?? false },
                        set: { value in
                            var updated = selected
                            updated.bypassed = value
                            model.setMasterEffect(updated)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    Spacer()
                    if openingEditor { ProgressView().controlSize(.small) }
                    Button("開啟原生介面", systemImage: "macwindow") { openNativeEditor(selected) }
                        .disabled(openingEditor)
                        .help("使用這台 Mac 上由外掛提供的原生編輯介面")
                }
                .disabled(model.busy != nil)
                if let editorError {
                    Text(editorError).foregroundStyle(.orange).font(.callout)
                }

                if let error {
                    Text(error).foregroundStyle(.orange).font(.callout)
                } else if loading {
                    ProgressView().controlSize(.small)
                } else if !parameters.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(parameters) { parameter in
                                parameterRow(parameter)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                    Button("套用參數") {
                        var updated = selected
                        for (address, value) in draft { updated.parameterValues[address] = value }
                        model.setMasterEffect(updated)
                        draft = [:]
                    }
                    .disabled(draft.isEmpty || model.busy != nil)
                }
            }
            Text("效果會用於多軌預聽及混音匯出。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: compact ? 320 : nil)
        .padding(compact ? 14 : 0)
        .onAppear { effects = MasterAudioUnit.availableEffects() }
        .task(id: selected) { await loadParameters(selected) }
        .environment(\.locale, language.locale)
    }

    private func openNativeEditor(_ effect: MasterEffect) {
        editorError = nil
        if MasterEffectEditorWindow.showExisting(for: model) { return }
        let document = model.file
        openingEditor = true
        Task {
            defer { openingEditor = false }
            do {
                let editor = try await MasterAudioUnit.openEditor(for: effect)
                guard model.file == document, model.session.masterEffect == effect else { return }
                MasterEffectEditorWindow.present(editor, for: model)
            } catch {
                if model.file == document, model.session.masterEffect == effect {
                    editorError = error.localizedDescription
                }
            }
        }
    }

    private func parameterRow(_ parameter: MasterEffectParameter) -> some View {
        let value = draft[parameter.address] ?? parameter.value
        return VStack(spacing: 1) {
            HStack {
                Text(parameter.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(value, format: .number.precision(.fractionLength(0...2))).monospacedDigit()
                if let unit = parameter.unitName { Text(unit) }
            }
            Slider(value: Binding(
                get: { draft[parameter.address] ?? parameter.value },
                set: { draft[parameter.address] = $0 }
            ), in: parameter.minValue...parameter.maxValue)
            .accessibilityLabel(parameter.name)
        }
        .font(.caption)
    }

    private func loadParameters(_ effect: MasterEffect?) async {
        parameters = []
        draft = [:]
        error = nil
        editorError = nil
        loading = false
        guard let effect, !effect.bypassed else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let values = try await MasterAudioUnit.parameters(for: effect)
            guard !Task.isCancelled else { return }
            parameters = values
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

@MainActor
private final class MasterEffectEditorWindow: NSWindowController, NSWindowDelegate {
    private static var openWindows: [ObjectIdentifier: MasterEffectEditorWindow] = [:]
    private let editor: MasterAudioUnit.Editor
    private weak var model: SessionModel?
    private let modelID: ObjectIdentifier
    private let projectURL: URL?

    private init(editor: MasterAudioUnit.Editor, model: SessionModel) {
        self.editor = editor
        self.model = model
        modelID = ObjectIdentifier(model)
        projectURL = model.file

        let preferred = editor.preferredSize
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1_280, height: 820)
        let viewport = NSSize(width: min(preferred.width, max(370, screen.width - 48)),
                              height: min(preferred.height, max(240, screen.height - 145)))
        let contentSize = NSSize(width: viewport.width, height: viewport.height + MasterEffectEditorContent.footerHeight)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: contentSize),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = editor.originalEffect.name
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = MasterEffectEditorContent(
            editor: editor, preferred: preferred, viewport: viewport,
            close: { [weak self] in self?.close() }, apply: { [weak self] in self?.apply() }
        )
        window.center()
    }

    required init?(coder: NSCoder) { return nil }

    static func showExisting(for model: SessionModel) -> Bool {
        guard let host = openWindows[ObjectIdentifier(model)] else { return false }
        guard host.matches(model) else {
            host.close()
            return false
        }
        host.window?.makeKeyAndOrderFront(nil)
        return true
    }

    static func present(_ editor: MasterAudioUnit.Editor, for model: SessionModel) {
        guard !showExisting(for: model) else { return }
        let host = MasterEffectEditorWindow(editor: editor, model: model)
        openWindows[ObjectIdentifier(model)] = host
        host.showWindow(nil)
    }

    private func matches(_ model: SessionModel) -> Bool {
        guard projectURL == model.file, var current = model.session.masterEffect else { return false }
        current.bypassed = editor.originalEffect.bypassed
        return current == editor.originalEffect
    }

    private func apply() {
        guard let model, matches(model) else {
            report("主輸出效果已變更，請關閉視窗並重新開啟外掛。")
            return
        }
        guard model.busy == nil else {
            report("請等目前的試聽或匯出準備完成，再套用設定。")
            return
        }
        do {
            var effect = try editor.storedEffect()
            effect.bypassed = model.session.masterEffect?.bypassed ?? effect.bypassed
            model.setMasterEffect(effect)
            close()
        } catch {
            report(error.localizedDescription)
        }
    }

    private func report(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    func windowWillClose(_ notification: Notification) {
        if Self.openWindows[modelID] === self { Self.openWindows.removeValue(forKey: modelID) }
    }
}

@MainActor
private final class MasterEffectEditorContent: NSViewController {
    static let footerHeight: CGFloat = 46

    private let editor: MasterAudioUnit.Editor
    private let preferred: NSSize
    private let viewport: NSSize
    private let close: () -> Void
    private let apply: () -> Void

    init(editor: MasterAudioUnit.Editor, preferred: NSSize, viewport: NSSize,
         close: @escaping () -> Void, apply: @escaping () -> Void) {
        self.editor = editor
        self.preferred = preferred
        self.viewport = viewport
        self.close = close
        self.apply = apply
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: viewport.width,
                                        height: viewport.height + Self.footerHeight))
        view = root

        // Keep the plug-in's view in a single AppKit hierarchy for its entire window lifetime.
        addChild(editor.viewController)
        let pluginView = editor.viewController.view
        pluginView.frame = NSRect(origin: .zero, size: preferred)
        let pluginContainer: NSView
        if viewport == preferred {
            pluginContainer = pluginView
        } else {
            let scroll = NSScrollView(frame: NSRect(origin: .zero, size: viewport))
            scroll.hasHorizontalScroller = preferred.width > viewport.width
            scroll.hasVerticalScroller = preferred.height > viewport.height
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            pluginView.autoresizingMask = []
            scroll.documentView = pluginView
            if !pluginView.isFlipped {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, preferred.height - viewport.height)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            pluginContainer = scroll
        }

        let note = NSTextField(labelWithString: AppText.label("套用後可在 BeatBlocks 試聽及匯出。"))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancel = NSButton(title: AppText.label("取消"), target: self, action: #selector(cancelEditor))
        cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: AppText.label("套用"), target: self, action: #selector(applyEditor))
        confirm.keyEquivalent = "\r"
        let footer = NSStackView(views: [note, NSView(), cancel, confirm])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        let divider = NSBox()
        divider.boxType = .separator
        for child in [pluginContainer, divider, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            pluginContainer.topAnchor.constraint(equalTo: root.topAnchor),
            pluginContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pluginContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pluginContainer.bottomAnchor.constraint(equalTo: divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: Self.footerHeight - 1),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: Self.footerHeight / 2)
        ])
    }

    @objc private func cancelEditor() { close() }
    @objc private func applyEditor() { apply() }
}
