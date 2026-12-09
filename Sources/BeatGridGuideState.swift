enum BeatGridGuideState {
    static let enabledPreference = "beatblocks.tutorialHintsEnabled"
    static let completedPreference = "beatblocks.beatGridTutorialCompleted"
    static let resetPreference = "beatblocks.tutorialHintsReset"

    enum Step: Equatable {
        case calibrate
        case apply

        var instructions: String {
            switch self {
            case .calibrate: "格線沒對準？停在第一拍，按「校準第一拍」。"
            case .apply: "按「套用拍格」儲存，接著播放確認。"
            }
        }
    }

    static let hoverHelp = "開啟「拍格」，讓剪切點和接段位置對齊拍點。"
}
