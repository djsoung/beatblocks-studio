import AppKit
import SwiftUI

struct ExportOptionsView: View {
    @ObservedObject var model: SessionModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var options: SessionExportOptions
    @State private var folderAccess: SandboxFileAccess.Access?

    init(model: SessionModel) {
        self.model = model
        _options = State(initialValue: model.makeExportOptions())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label("匯出混音", "Export Mix"))
                    .font(.system(size: 24, weight: .semibold))
                Text(label("選擇音檔格式和儲存位置。", "Choose a file format and destination."))
                    .font(.callout)
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            .padding(.bottom, 19)

            Divider().overlay(BeatBlocksPalette.line)

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    fieldLabel("檔名", "File name")
                    HStack(spacing: 8) {
                        TextField(label("混音檔名", "Mix file name"), text: $options.filename)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(label("檔名", "File name"))
                        Text(verbatim: ".\(options.format.rawValue)")
                            .foregroundStyle(BeatBlocksPalette.secondary)
                    }
                }
                GridRow {
                    fieldLabel("存放位置", "Destination")
                    HStack(spacing: 8) {
                        TextField(label("資料夾路徑", "Folder path"), text: $options.directory)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(label("存放位置", "Destination"))
                        Button(label("瀏覽…", "Browse…"), action: chooseDirectory)
                    }
                }
                if let hint = destinationHint {
                    GridRow {
                        Color.clear.frame(width: 1, height: 0)
                        Text(hint).font(.caption).foregroundStyle(BeatBlocksPalette.secondary)
                    }
                }
                GridRow {
                    fieldLabel("格式", "Format")
                    Picker(label("格式", "Format"), selection: $options.format) {
                        Text(verbatim: "WAV").tag(SessionExportFormat.wav)
                        Text(verbatim: "MP3").tag(SessionExportFormat.mp3)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                if options.format == .wav {
                    GridRow {
                        fieldLabel("取樣率", "Sample rate")
                        Picker(label("取樣率", "Sample rate"), selection: $options.sampleRate) {
                            ForEach(ExportSampleRate.allCases) { option in Text(verbatim: option.label).tag(option) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        fieldLabel("位元深度", "Bit depth")
                        Picker(label("位元深度", "Bit depth"), selection: $options.bitDepth) {
                            ForEach(ExportBitDepth.allCases) { option in Text(verbatim: option.label).tag(option) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        fieldLabel("聲道", "Channels")
                        Picker(label("聲道", "Channels"), selection: $options.channels) {
                            Text(label("立體聲", "Stereo")).tag(ExportChannels.stereo)
                            Text(label("單聲道", "Mono")).tag(ExportChannels.mono)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                } else {
                    GridRow {
                        fieldLabel("編碼", "Encoding")
                        Text(label("固定 320 kbps・48 kHz 立體聲", "Constant 320 kbps • 48 kHz stereo"))
                            .font(.callout)
                            .foregroundStyle(BeatBlocksPalette.secondary)
                    }
                }
                GridRow {
                    fieldLabel("範圍", "Range")
                    Picker(label("範圍", "Range"), selection: $options.timeRange) {
                        Text(label("整個 Session", "Entire Session")).tag(ExportTimeRange.session)
                        Text(label("所選片段範圍", "Selected Clip Range")).tag(ExportTimeRange.selection)
                            .disabled(model.exportSelectionRange == nil)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                if options.timeRange == .selection, let range = model.exportSelectionRange {
                    GridRow {
                        Color.clear.frame(width: 1, height: 0)
                        Text(verbatim: formatTime(range.lowerBound, precise: true) + "–" + formatTime(range.upperBound, precise: true)
                             + "  " + label("包含範圍內所有可聽音軌", "Includes all audible tracks in range"))
                            .font(.caption)
                            .foregroundStyle(BeatBlocksPalette.secondary)
                    }
                }
            }
            .padding(.vertical, 17)

            Divider().overlay(BeatBlocksPalette.line)

            HStack(alignment: .top, spacing: 25) {
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(options.format == .wav ? label("包含標記", "Include markers") : label("以章節儲存標記", "Include markers as chapters"),
                           isOn: $options.includeMarkers)
                    Toggle(label("寫入標題與編輯器資料", "Include title and editor metadata"), isOn: $options.includeMetadata)
                }
                .toggleStyle(.checkbox)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel("完成後", "After export")
                    Picker(label("完成後", "After export"), selection: $options.completionAction) {
                        Text(label("不用開啟", "Do nothing")).tag(ExportCompletionAction.none)
                        Text(label("在 Finder 顯示", "Show in Finder")).tag(ExportCompletionAction.reveal)
                        Text(label("開啟音檔", "Open the file")).tag(ExportCompletionAction.open)
                    }
                    .labelsHidden()
                    .frame(minWidth: 140)
                }
            }
            .padding(.vertical, 15)

            Divider().overlay(BeatBlocksPalette.line)

            HStack(spacing: 9) {
                Spacer()
                Button(label("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(label("匯出", "Export")) { _ = model.performExport(options, folderSelection: folderAccess) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(destinationHint != nil || model.busy != nil
                              || (options.timeRange == .selection && model.exportSelectionRange == nil))
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 23)
        .padding(.vertical, 21)
        .frame(width: 590)
        .background(BeatBlocksPalette.panel)
        .foregroundStyle(BeatBlocksPalette.ink)
        .tint(BeatBlocksPalette.accent)
    }

    private func fieldLabel(_ chinese: String, _ english: String) -> some View {
        Text(label(chinese, english))
            .font(.callout.weight(.medium))
            .frame(minWidth: 76, alignment: .leading)
    }

    private func label(_ chinese: String, _ english: String) -> String {
        locale.language.languageCode?.identifier == "en" ? english : chinese
    }

    private var destinationHint: String? {
        guard let output = options.outputURL else {
            return label("請填寫有效的檔名與資料夾路徑。", "Enter a valid file name and folder path.")
        }
        #if !BEATBLOCKS_MAC_APP_STORE
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: output.deletingLastPathComponent().path, isDirectory: &directory),
              directory.boolValue else {
            return label("請選擇已存在的資料夾。", "Choose an existing folder.")
        }
        #else
        // Permission may only be granted when the user confirms the export.
        _ = output
        #endif
        return nil
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = options.outputURL?.deletingLastPathComponent()
        panel.prompt = label("選擇資料夾", "Choose Folder")
        if panel.runModal() == .OK, let folder = panel.url {
            folderAccess = SandboxFileAccess.selected(folder, writable: true)
            options.directory = folder.path
        }
    }
}
