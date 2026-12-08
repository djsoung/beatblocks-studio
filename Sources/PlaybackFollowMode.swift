enum PlaybackFollowMode: String, CaseIterable {
    case off, page, center

    var title: String {
        switch self {
        case .off: "關閉"
        case .page: "翻頁跟隨"
        case .center: "播放頭置中"
        }
    }
}
