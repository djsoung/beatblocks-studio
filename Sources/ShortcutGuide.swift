import SwiftUI

struct ShortcutGuide: View {
    let profile: ShortcutProfile
    @Environment(\.dismiss) private var dismiss

    private struct Entry: Identifiable {
        let keys: String
        let action: LocalizedStringKey
        var id: String { keys }

        init(_ keys: String, _ action: LocalizedStringKey) {
            self.keys = keys
            self.action = action
        }
    }

    private var profileName: String {
        switch profile {
        case .beatBlocks: "BeatBlocks"
        case .audition: "Adobe Audition"
        case .djay: "djay Pro"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("快捷鍵說明").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 5) {
                        Text("目前快捷鍵配置")
                        Text(verbatim: profileName)
                    }
                    .font(.caption)
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    section("檔案", files)
                    section("共用操作", shared)
                    section("多軌剪輯", timeline)
                    if BuildEdition.isPro { section("編曲", pads) }
                    section("Adobe Audition 配置", audition)
                    section("djay Pro 配置", djay)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 568, height: 548)
    }

    private var files: [Entry] {
        [
            .init("⌘N", "新增 Session"), .init("⌘O", "開啟 Session"), .init("⌘I", "匯入音檔"),
            .init("⌘S", "儲存 Session"), .init("⇧⌘S", "另存 Session…"), .init("⇧⌘E", "輸出混音"),
            .init("⌘,", "設定"),
        ]
    }

    private var shared: [Entry] {
        [
            .init("Space", "播放／暫停"), .init("L", "切換循環播放"), .init("0", "切換單曲與多軌"),
            .init("Tab", "跟著拍點按（單曲拍格校正）"),
            .init("+ / = / −", "放大／縮小波形與時間軸"), .init("M", "加入標記"),
            .init("⌘Z", "復原"), .init("⇧⌘Z", "重做"),
            .init("↑ / ↓", "微調有焦點的旋鈕或推桿"),
        ]
    }

    private var timeline: [Entry] {
        TimelineTool.allCases.map { .init($0.rawValue.uppercased(), LocalizedStringKey($0.title)) } + [
            .init("E", "音量線"), .init("S", "切換拍點吸附"), .init("⇧M", "在播放頭加時間軸標記"),
            .init("⌘A", "全選方塊"), .init("⌘X", "剪下"), .init("⌘C", "複製"), .init("⌘V", "貼到播放頭"),
            .init("Delete / Backspace", "刪除所選方塊"), .init("⌘G", "群組選取方塊"), .init("⇧⌘G", "解除群組"),
            .init("⇧", "按住點擊以延伸選取"), .init("⌘", "按住點擊以切換選取"),
            .init("⌥", "拍格模式中按住可暫停吸附"),
        ]
    }

    private var pads: [Entry] {
        let labels: [LocalizedStringKey] = ["Pad 1–4", "Pad 5–8", "Pad 9–12", "Pad 13–16"]
        return labels.enumerated().map { row, label in
            let indices = (row * 4)..<(row * 4 + 4)
            return Entry(indices.map { ArrangementPadShortcut.key(for: $0) }.joined(separator: " "), label)
        }
    }

    private var audition: [Entry] {
        [
            .init("1", "切換單曲與多軌"), .init("Home / End", "跳到開頭／結尾"),
            .init("M / *", "加入標記"), .init("⌘← / ⌘→", "跳到前後標記或片段邊界"),
            .init("⌥⌘← / ⌥⌘→", "跳到前後標記"), .init("⌘K", "在播放頭切開"),
        ]
    }

    private var djay: [Entry] {
        [
            .init("1", "播放／暫停"), .init("2", "將此音軌選取片段同步 BPM"),
            .init("3 / 4", "跳到前一拍／下一拍"),
        ] + (BuildEdition.isPro ? [.init("5", "切換所選音軌的外掛旁通")] : []) + [
            .init("⌥2", "設定第一拍"), .init("⌘+ / ⌘−", "放大／縮小波形與時間軸"),
            .init("⌃⌥3 / ⌃⌥4", "降低／提高 BPM"), .init("⌃⌥5", "切換鎖定音高"),
            .init("⌃Q ↑ / ⌃A ↓", "音量"), .init("⌃W ↑ / ⌃S ↓", "低頻"),
            .init("⌃E ↑ / ⌃D ↓", "中頻"), .init("⌃R ↑ / ⌃F ↓", "高頻"),
            .init("Q W E R T", "跳到 Cue（單曲）"), .init("⌥ + Q W E R T", "儲存 Cue（單曲）"),
        ]
    }

    private func section(_ title: LocalizedStringKey, _ entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    HStack(spacing: 12) {
                        Text(entry.action)
                        Spacer(minLength: 8)
                        Text(verbatim: entry.keys)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    if entry.id != entries.last?.id { Divider() }
                }
            }
            .font(.system(size: 12))
            .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}
