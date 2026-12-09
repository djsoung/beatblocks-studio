import Foundation

// swiftc -parse-as-library Sources/SidebarPaneLayout.swift Checks/SidebarPaneSmoke.swift -o /tmp/sidebar-check
@main
enum SidebarPaneSmoke {
    static func main() {
        let height = 750.0
        let initial = SidebarPaneLayout(height: height, split: nil)
        expect(initial.files, 160)
        expect(initial.history, 143)
        expectTotal(initial, height)

        let filesLarger = initial.moving(.files, by: 73)
        expect(filesLarger.files, initial.files + 73)
        expect(filesLarger.segments, initial.segments - 73)
        expect(filesLarger.history, initial.history)
        let historyLarger = filesLarger.moving(.history, by: -35)
        expect(historyLarger.history, initial.history + 35)
        expect(historyLarger.segments, initial.segments - 108)
        expect(historyLarger.files, filesLarger.files)

        let raw = historyLarger.split!.rawValue
        let stored = SidebarPaneLayout.Split(rawValue: raw)!
        let restored = SidebarPaneLayout(height: height, split: stored)
        expect(restored.files, historyLarger.files)
        expect(restored.history, historyLarger.history)
        expectTotal(restored, height)

        let shorter = SidebarPaneLayout(height: 430, split: stored)
        assert(shorter.files >= 110 && shorter.history >= 68 && shorter.segments >= 152)
        expectTotal(shorter, 430)
        expect(shorter.split!.files, stored.files)
        expect(shorter.split!.history, stored.history)
        let tallAgain = SidebarPaneLayout(height: height, split: stored)
        expect(tallAgain.files, restored.files)
        expect(tallAgain.history, restored.history)

        let largeDrag = restored.moving(.files, by: 1_000)
        expect(largeDrag.segments, 152)
        expect(largeDrag.history, restored.history)
        let smallDrag = restored.moving(.files, by: -1_000)
        expect(smallDrag.files, 110)
        expect(smallDrag.history, restored.history)
        let largeHistory = restored.moving(.history, by: -1_000)
        expect(largeHistory.segments, 152)
        expect(largeHistory.files, restored.files)
        expect(restored.moving(.history, by: 1_000).history, 68)

        for height in [0.0, 2, 200, 346] {
            let tiny = SidebarPaneLayout(height: height, split: stored)
            assert(tiny.files >= 0 && tiny.history >= 0 && tiny.segments >= 0 && !tiny.canResize)
            assert(tiny.moving(.files, by: 50) == tiny && tiny.split == nil)
            expectTotal(tiny, height)
        }
        assert(restored.moving(.history, by: .nan) == restored)
        for invalid in ["", "wrong", "nan,0", "0,-0.1", "0.9,0.9", "1,0,0"] {
            assert(SidebarPaneLayout.Split(rawValue: invalid) == nil)
        }
        print("Sidebar layout: both dividers, adjacent panes, minimum heights, short windows, and stored proportions verified")
    }

    private static func expectTotal(_ layout: SidebarPaneLayout, _ height: Double) {
        expect(layout.files + layout.segments + layout.history + 2 * layout.dividerHeight, height)
    }

    private static func expect(_ value: Double, _ wanted: Double) {
        assert(abs(value - wanted) < 0.000_001, "Expected \(wanted), got \(value)")
    }
}
