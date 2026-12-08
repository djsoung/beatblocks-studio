import AppKit
import SwiftUI

enum AppLanguage: String {
    case traditionalChinese = "zh-Hant-TW"
    case english = "en"

    var locale: Locale { Locale(identifier: rawValue) }

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: "beatblocks.language").flatMap(AppLanguage.init(rawValue:))
            ?? .traditionalChinese
    }
}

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

enum AppText {
    private static let english = Bundle.main.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:))

    static func label(_ key: String) -> String {
        guard AppLanguage.current == .english else { return key }
        return english?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: label(key), locale: AppLanguage.current.locale, arguments: arguments)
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
    @AppStorage("beatblocks.trackHeight") private var laneHeight = 112.0
    @AppStorage("beatblocks.shortcutProfile") private var shortcutProfile: ShortcutProfile = .beatBlocks
    @AppStorage("beatblocks.showChannelLines") private var showChannelLines = true
    @AppStorage("beatblocks.automaticallyChecksForUpdates") private var automaticallyChecksForUpdates = true

    var body: some View {
        Form {
            Section("介面") {
                Picker("語言", selection: $language) {
                    Text(verbatim: "繁體中文").tag(AppLanguage.traditionalChinese)
                    Text(verbatim: "English").tag(AppLanguage.english)
                }
                Picker("顏色模式", selection: $appearance) {
                    Text("跟隨系統").tag(AppAppearance.system)
                    Text("深色").tag(AppAppearance.dark)
                    Text("淺色").tag(AppAppearance.light)
                }
                Slider(value: $laneHeight, in: 80...240) { Text("音軌高度") }
                Toggle("顯示左右聲道線", isOn: $showChannelLines)
            }
            Section("多軌剪輯") {
                Toggle("拍點吸附（S）", isOn: $model.beatSnap)
                Toggle("疑似跑拍警告", isOn: $timingAlertsEnabled)
            }
            Section("快捷鍵") {
                Picker("快捷鍵配置", selection: $shortcutProfile) {
                    Text(verbatim: "BeatBlocks").tag(ShortcutProfile.beatBlocks)
                    Text(verbatim: "Adobe Audition").tag(ShortcutProfile.audition)
                    Text(verbatim: "djay Pro").tag(ShortcutProfile.djay)
                }
            }
            Section("輸出") {
                Picker("預設匯出格式", selection: $preferredExport) {
                    Text("WAV 48 kHz／24-bit").tag(SessionExportFormat.wav)
                    Text("MP3 320 kbps").tag(SessionExportFormat.mp3)
                }
            }
            Section("更新") {
                Toggle("自動檢查更新", isOn: $automaticallyChecksForUpdates)
            }
        }
        .formStyle(.grouped)
        .padding(.bottom, 12)
        .frame(width: 430)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.locale, language.locale)
        .tint(BeatBlocksPalette.accent)
    }
}
