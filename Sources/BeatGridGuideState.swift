import Foundation

struct BeatGridGuideState {
    enum Notice: Equatable {
        case calibration(UUID)
        case recut(UUID)

        var title: String {
            switch self {
            case .calibration: "拍格線沒有對到拍點？"
            case .recut: "拍格已更新，可以用新拍格重新切段"
            }
        }

        var directions: String {
            switch self {
            case .calibration:
                "如果你聽到的拍點跟畫面上的格線對不起來，請先到『單曲』頁面試聽，找到音樂真正的第一拍。把播放指針停在那一拍，按『校準第一拍』，再按『套用拍格』。套用後，可以再播放一小段，確認格線有沒有對上你聽到的拍點。第一拍不一定是音檔一開始的位置，請以實際聽到的拍點為準。"
            case .recut:
                "如果你已經切過這首歌，可以直接按『重新分析並切割』，讓系統依新的拍格重新切段。想把歌曲恢復成一整段再從頭剪，就先按『還原成整首』，再重新切割。"
            }
        }
    }

    static let hoverHelp = "剪同一首歌、把前後兩段接起來時，若怕切點落在兩拍之間，可以開啟『拍格』，讓剪切點和接段位置對齊拍點。接好後建議從接點前一小段開始試聽，確認節奏接得順。"

    private(set) var notice: Notice?
    private var loaded: Set<UUID> = []
    private var appliedGrid: UUID?

    mutating func didLoad(_ sourceID: UUID) {
        guard loaded.insert(sourceID).inserted else { return }
        notice = .calibration(sourceID)
    }

    mutating func didApplyGrid(to sourceID: UUID) {
        if notice == .calibration(sourceID) { notice = nil }
        appliedGrid = sourceID
    }

    mutating func returnedToMultitrack(containsSource: (UUID) -> Bool) {
        guard let sourceID = appliedGrid else { return }
        appliedGrid = nil
        if containsSource(sourceID) { notice = .recut(sourceID) }
    }

    mutating func dismiss() { notice = nil }
}
