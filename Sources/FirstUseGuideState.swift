import Foundation

enum FirstUseTip: String, CaseIterable {
    case importSong
    case calibrateFirstBeat
    case eightCounts
    case stem
    case continuousEffects
    case outEffects

    var message: String {
        switch self {
        case .importSong:
            "如果拍子不準，請到「單曲」做調整。"
        case .calibrateFirstBeat:
            "請把播放指針移到歌曲的第一拍，先按「校準第一拍」，再按「套用拍格」，讓格線對齊拍點。"
        case .eightCounts:
            "選取你想保留的八拍段落，再按「保留所選」。未選取的段落會從編輯結果中移除，保留的段落會依原本順序自動接起來。原始歌曲不會被刪除。"
        case .stem:
            "選取方塊後，可以在這裡挑選這個方塊要保留的聲音。"
        case .continuousEffects:
            "在這裡選擇要套用在這個方塊播放期間的效果。"
        case .outEffects:
            "在這裡選擇方塊結尾的效果，用來收尾或接到下一段。"
        }
    }
}

struct FirstUseGuideContext: Equatable {
    let visible: Set<FirstUseTip>
    let ready: Bool
}

struct FirstUseGuideState {
    static let seenPreference = "beatblocks.proFirstUseTipsSeen"

    private(set) var active: FirstUseTip?
    private var pending: [FirstUseTip] = []

    var isTrackingEightCounts: Bool { active == .eightCounts || pending.contains(.eightCounts) }

    static func readSeen(_ storage: String) -> Set<FirstUseTip> {
        Set(storage.split(separator: ",").compactMap { FirstUseTip(rawValue: String($0)) })
    }

    static func record(_ tip: FirstUseTip, in storage: String) -> String {
        // Keep keys from newer releases when adding a key this version knows.
        var keys = Set(storage.split(separator: ",").map(String.init))
        keys.insert(tip.rawValue)
        return keys.sorted().joined(separator: ",")
    }

    mutating func request(_ tip: FirstUseTip, in context: FirstUseGuideContext,
                          seen: Set<FirstUseTip>) -> FirstUseTip? {
        guard context.visible.contains(tip), !seen.contains(tip), active != tip else { return nil }
        if !pending.contains(tip) { pending.append(tip) }
        return advance(in: context, seen: seen)
    }

    mutating func dismiss(_ tip: FirstUseTip) {
        if active == tip { active = nil }
    }

    mutating func advance(in context: FirstUseGuideContext, seen: Set<FirstUseTip>) -> FirstUseTip? {
        if let active, !context.visible.contains(active) { self.active = nil }
        pending.removeAll { seen.contains($0) || !context.visible.contains($0) }
        guard context.ready, active == nil, !pending.isEmpty else { return nil }
        let next = pending.removeFirst()
        active = next
        return next
    }
}
