import Foundation

struct SidebarPaneLayout: Equatable {
    enum Divider: Equatable { case files, history }

    struct Split: RawRepresentable, Equatable {
        let files: Double
        let history: Double

        init(files: Double, history: Double) {
            self.files = min(1, max(0, files))
            self.history = min(1 - self.files, max(0, history))
        }

        init?(rawValue: String) {
            let values = rawValue.split(separator: ",")
            guard values.count == 2, let files = Double(values[0]), let history = Double(values[1]),
                  files.isFinite, history.isFinite, (0...1).contains(files), (0...1).contains(history),
                  files + history <= 1.000_000_001 else { return nil }
            self.init(files: files, history: history)
        }

        var rawValue: String { "\(files),\(history)" }
    }

    let dividerHeight: Double
    private let totalPaneHeight: Double
    private let minimumFiles: Double
    private let minimumSegments: Double
    private let minimumHistory: Double
    private let spareHeight: Double
    private(set) var files: Double
    private(set) var history: Double

    var segments: Double { max(0, totalPaneHeight - files - history) }
    var canResize: Bool { spareHeight > 0.001 }
    var split: Split? {
        guard canResize else { return nil }
        return Split(files: (files - minimumFiles) / spareHeight,
                     history: (history - minimumHistory) / spareHeight)
    }

    init(height: Double, split: Split?) {
        let height = height.isFinite ? max(0, height) : 0
        dividerHeight = min(8, height / 2)
        totalPaneHeight = height - 2 * dividerHeight

        // Each pane keeps enough room for its controls and a first item at regular window sizes.
        let minima = (files: 110.0, segments: 152.0, history: 68.0)
        let minimumTotal = minima.files + minima.segments + minima.history
        let minimumScale = min(1, totalPaneHeight / minimumTotal)
        minimumFiles = minima.files * minimumScale
        minimumSegments = minima.segments * minimumScale
        minimumHistory = minima.history * minimumScale
        spareHeight = max(0, totalPaneHeight - minimumTotal)
        if let split {
            files = minimumFiles + split.files * spareHeight
            history = minimumHistory + split.history * spareHeight
        } else {
            let extraFiles = max(0, min(160, max(110, height * 0.26)) - minimumFiles)
            let extraHistory = max(0, min(143, max(95, height * 0.21)) - minimumHistory)
            let totalExtra = extraFiles + extraHistory
            let factor = totalExtra > 0 ? min(1, spareHeight / totalExtra) : 0
            files = minimumFiles + extraFiles * factor
            history = minimumHistory + extraHistory * factor
        }
    }

    func moving(_ divider: Divider, by offset: Double) -> Self {
        guard canResize, offset.isFinite else { return self }
        var result = self
        switch divider {
        case .files:
            let maximum = max(minimumFiles, totalPaneHeight - history - minimumSegments)
            result.files = min(maximum, max(minimumFiles, files + offset))
        case .history:
            let maximum = max(minimumHistory, totalPaneHeight - files - minimumSegments)
            result.history = min(maximum, max(minimumHistory, history - offset))
        }
        return result
    }
}
