import AppKit
import SwiftUI

enum AppAppearance: String {
    case system, dark, light

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

enum BeatBlocksPalette {
    static let canvas = adaptive(dark: 0x1A1B1D, light: 0xEDF0F3)
    static let panel = adaptive(dark: 0x212326, light: 0xF8FAFC)
    static let control = adaptive(dark: 0x292C31, light: 0xE3E8EE)
    static let accent = adaptive(dark: 0x73BAFF, light: 0x155DB1)
    static let onAccent = adaptive(dark: 0x1A1B1D, light: 0xFFFFFF)
    static let ink = adaptive(dark: 0xECF1F6, light: 0x192630)
    static let secondary = adaptive(dark: 0xAFBDCB, light: 0x4C5C6D)
    static let line = adaptive(dark: 0xFFFFFF, light: 0x24374A).opacity(0.15)
    static let grid = adaptive(dark: 0xFFFFFF, light: 0x173758)
    static let well = adaptive(dark: 0x10141A, light: 0xE8EDF3)
    static let mixerRail = adaptive(dark: 0x384554, light: 0xCED9E5)
    static let mixerRailEdge = adaptive(dark: 0x73899D, light: 0x5D7288)
    static let waveform = adaptive(dark: 0x182025, light: 0xD8E4E7)
    static let cue = adaptive(dark: 0xB9F985, light: 0x24634B)
    static let onCue = adaptive(dark: 0x10141A, light: 0xFFFFFF)
    static let overviewSelection = adaptive(dark: 0xD4EDF5, light: 0x334F69)

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                           green: Double((rgb >> 8) & 255) / 255,
                           blue: Double(rgb & 255) / 255, alpha: 1)
        })
    }
}

struct AppSettingsView: View {
    @ObservedObject var model: SessionModel
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    @AppStorage("beatblocks.appearance") private var appearance: AppAppearance = .dark
    @AppStorage("beatblocks.exportFormat") private var preferredExport: SessionExportFormat = .wav
    @AppStorage("beatblocks.sameSongTimingAlert") private var timingAlertsEnabled = true
    @AppStorage(BeatGridGuideState.enabledPreference) private var tutorialHintsEnabled = !BuildEdition.isMacAppStore
    @AppStorage(BeatGridGuideState.completedPreference) private var beatGridTutorialCompleted = false
    @AppStorage(BeatGridGuideState.resetPreference) private var tutorialHintsReset = 0
    @AppStorage(FirstUseGuideState.seenPreference) private var seenFirstUseTips = ""
    @AppStorage("beatblocks.trackHeight") private var laneHeight = 112.0
    @AppStorage("beatblocks.shortcutProfile") private var shortcutProfile: ShortcutProfile = .beatBlocks
    @AppStorage("beatblocks.showChannelLines") private var showChannelLines = true
    @AppStorage("beatblocks.automaticallyChecksForUpdates") private var automaticallyChecksForUpdates = true
    @AppStorage(SessionMediaStorage.preferenceKey) private var mediaStorage: SessionMediaStorage = .copyInProject
    @AppStorage("beatblocks.autoBackupMinutes") private var autoBackupMinutes = 5
    @AppStorage("beatblocks.autoBackupCount") private var autoBackupCount = 10
    @AppStorage("beatblocks.autoBackupPath") private var autoBackupPath = ""
    @AppStorage("beatblocks.sourcePlaybackFollow") private var sourcePlaybackFollow: PlaybackFollowMode = .off
    @AppStorage("beatblocks.multitrackPlaybackFollow") private var multitrackPlaybackFollow: PlaybackFollowMode = .off
    @State private var selectedPage: SettingsPage = .interface
    @State private var shortcutGuideOpen = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Label(selectedPage.title, systemImage: selectedPage.icon)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 21)
                    .padding(.vertical, 15)
                Divider()
                Form { pageContent }
                    .formStyle(.grouped)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 690, height: 452)
        .sheet(isPresented: $shortcutGuideOpen) { ShortcutGuide(profile: shortcutProfile) }
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.locale, language.locale)
        .tint(BeatBlocksPalette.accent)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("設定")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(BeatBlocksPalette.secondary)
                .padding(.leading, 9)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(SettingsPage.available, id: \.self) { page in
                let selected = page == selectedPage
                Button {
                    selectedPage = page
                } label: {
                    Label(page.title, systemImage: page.icon)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? BeatBlocksPalette.accent : BeatBlocksPalette.ink)
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                        .background(selected ? BeatBlocksPalette.accent.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 158)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(BeatBlocksPalette.panel)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch selectedPage {
        case .interface:
            interfaceSettings
        case .playback:
            playbackSettings
        case .audio:
            Section { AudioOutputPicker(model: model) }
        case .saving:
            savingSettings
        case .backup:
            backupSettings
        case .shortcuts:
            Section {
                Button("快捷鍵說明", systemImage: "keyboard") { shortcutGuideOpen = true }
            }
        case .export:
            Section {
                Picker("預設匯出格式", selection: $preferredExport) {
                    Text("WAV 48 kHz／24-bit").tag(SessionExportFormat.wav)
                    Text("MP3 320 kbps").tag(SessionExportFormat.mp3)
                }
            }
        case .updates:
            Section {
                Toggle("自動檢查更新", isOn: $automaticallyChecksForUpdates)
            }
        }
    }

    @ViewBuilder
    private var interfaceSettings: some View {
        Section {
            Picker("語言", selection: $language) {
                Text(verbatim: "繁體中文").tag(AppLanguage.traditionalChinese)
                Text(verbatim: "English").tag(AppLanguage.english)
            }
            Picker("顏色模式", selection: $appearance) {
                Text("跟隨系統").tag(AppAppearance.system)
                Text("深色").tag(AppAppearance.dark)
                Text("淺色").tag(AppAppearance.light)
            }
            Slider(value: $laneHeight, in: TimelineZoom.trackHeightLimits) { Text("音軌高度") }
            Toggle("顯示左右聲道線", isOn: $showChannelLines)
        }
        Section("提示與教學") {
            Toggle("顯示提示與教學", isOn: $tutorialHintsEnabled)
            Button("重置教學提示", systemImage: "arrow.counterclockwise") {
                beatGridTutorialCompleted = false
                seenFirstUseTips = ""
                tutorialHintsReset &+= 1
            }
        }
        Section("系統資訊") {
            LabeledContent("實體記憶體", value: ByteCountFormatter.string(
                fromByteCount: Int64(clamping: ProcessInfo.processInfo.physicalMemory), countStyle: .memory
            ))
        }
    }

    @ViewBuilder
    private var playbackSettings: some View {
        Section("播放頭跟隨") {
            followPicker("單曲", selection: $sourcePlaybackFollow)
            followPicker("多軌剪輯", selection: $multitrackPlaybackFollow)
        }
        Section("多軌剪輯") {
            Toggle("拍點吸附（S）", isOn: $model.beatSnap)
            Toggle("疑似跑拍警告", isOn: $timingAlertsEnabled)
        }
    }

    private func followPicker(_ title: LocalizedStringKey, selection: Binding<PlaybackFollowMode>) -> some View {
        Picker(title, selection: selection) {
            ForEach(PlaybackFollowMode.allCases, id: \.self) { mode in
                Text(LocalizedStringKey(mode.title)).tag(mode)
            }
        }
    }

    private var savingSettings: some View {
        Section("音檔存放方式") {
            Picker("新專案預設", selection: $mediaStorage) {
                ForEach(SessionMediaStorage.allCases, id: \.self) { option in
                    Text(LocalizedStringKey(option.optionTitle)).tag(option)
                }
            }
            Text(LocalizedStringKey(mediaStorage == .copyInProject
                 ? "原音檔和已分離的 Stem 會複製到專案的 Conformed Files。"
                 : "Session 會連結目前的音檔位置。搬移專案時，請保留原音檔。"))
                .foregroundStyle(BeatBlocksPalette.secondary)
            Text("第一次儲存或另存時，可選用不同的存放方式。")
                .foregroundStyle(BeatBlocksPalette.secondary)
        }
    }

    @ViewBuilder
    private var backupSettings: some View {
        Section {
            Picker("自動備份頻率", selection: $autoBackupMinutes) {
                Text("關閉").tag(0)
                ForEach([1, 3, 5, 10, 15, 30], id: \.self) { minutes in
                    Text(AppText.format("每 %lld 分鐘", minutes)).tag(minutes)
                }
            }
            Stepper(value: $autoBackupCount, in: 1...30) {
                LabeledContent("保留備份份數") {
                    Text(autoBackupCount, format: .number).monospacedDigit()
                }
            }
        }
        Section("備份資料夾") {
            if autoBackupPath.isEmpty {
                Text("使用預設備份位置")
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            let path = SessionPackage.autoBackupDirectory(for: model.file, customDirectory: customBackupFolder).path
            Text(verbatim: path)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(path)
            HStack(spacing: 8) {
                Button("選擇資料夾…", systemImage: "folder", action: chooseBackupFolder)
                Button("恢復預設位置") { autoBackupPath = "" }
                    .disabled(autoBackupPath.isEmpty)
            }
        }
    }

    private var customBackupFolder: URL? {
        guard autoBackupPath.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: autoBackupPath, isDirectory: true)
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = AppText.label("備份資料夾")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = customBackupFolder
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let access = SandboxFileAccess.selected(folder, writable: true)
        autoBackupPath = access.url.standardizedFileURL.path
    }
}

private enum SettingsPage: CaseIterable {
    case interface, playback, audio, saving, backup, shortcuts, export, updates

    static var available: [Self] {
        BuildEdition.isMacAppStore ? allCases.filter { $0 != .shortcuts && $0 != .updates } : allCases
    }

    var title: LocalizedStringKey {
        switch self {
        case .interface: "介面"
        case .playback: "播放"
        case .audio: "聲音"
        case .saving: "儲存"
        case .backup: "自動備份"
        case .shortcuts: "快捷鍵"
        case .export: "輸出"
        case .updates: "更新"
        }
    }

    var icon: String {
        switch self {
        case .interface: "macwindow"
        case .playback: "play.circle"
        case .audio: "speaker.wave.2"
        case .saving: "externaldrive"
        case .backup: "clock.arrow.circlepath"
        case .shortcuts: "keyboard"
        case .export: "square.and.arrow.up"
        case .updates: "arrow.down.circle"
        }
    }
}
