import AppKit
import SwiftUI

@MainActor
final class TimelineFrameUpdates {
    private static let interval = 1.0 / 60
    private var lastUpdate = -Double.infinity
    private var scheduledUpdate: Timer?
    private var pending: (() -> Void)?

    func submit(_ update: @escaping () -> Void) {
        pending = update
        guard scheduledUpdate == nil else { return }
        let earliest = lastUpdate + Self.interval
        let wait = max(0.001, earliest - ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        // AppKit can enter a nested event-tracking loop while a slider is held.
        scheduledUpdate = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func flush() {
        scheduledUpdate?.invalidate()
        scheduledUpdate = nil
        guard let update = pending else { return }
        pending = nil
        lastUpdate = ProcessInfo.processInfo.systemUptime
        update()
    }

    func cancel() {
        scheduledUpdate?.invalidate()
        scheduledUpdate = nil
        pending = nil
    }
}

struct TimelineFocus {
    let id = UUID()
    let time: Double
    var scale: Double? = nil
    var viewportFraction = 0.5

    func offset(at scale: Double, viewportWidth: Double, documentWidth: Double) -> Double {
        let raw = time * scale - viewportWidth * min(1, max(0, viewportFraction))
        return min(max(0, documentWidth - viewportWidth), max(0, raw))
    }
}

struct TimelineVisibleRange: Equatable, Sendable {
    var start: Double = 0
    var duration: Double = 0
    var pointsPerSecond: Double = 0

    static let zero = Self()

    func zoomFocus(near time: Double) -> TimelineFocus {
        let time = time.isFinite ? max(0, time) : 0
        guard duration.isFinite, duration > 0, start.isFinite else { return TimelineFocus(time: time) }
        let fraction = (time - start) / duration
        return (0...1).contains(fraction)
            ? TimelineFocus(time: time, viewportFraction: fraction)
            : TimelineFocus(time: max(0, start + duration / 2))
    }
}

extension PlaybackFollowMode {
    func focus(at time: Double, viewport: TimelineVisibleRange, documentDuration: Double) -> TimelineFocus? {
        guard self != .off, time.isFinite, documentDuration.isFinite,
              viewport.start.isFinite, viewport.duration.isFinite, viewport.duration > 0,
              viewport.pointsPerSecond.isFinite, viewport.pointsPerSecond > 0 else { return nil }
        if self == .page, time >= viewport.start,
           time < viewport.start + viewport.duration * 0.98 { return nil }
        let anchor = TimelineFocus(time: time, viewportFraction: self == .page ? 0.08 : 0.5)
        let scale = viewport.pointsPerSecond
        let target = anchor.offset(at: scale, viewportWidth: viewport.duration * scale,
                                   documentWidth: documentDuration * scale)
        let threshold = self == .center ? 4.0 : 1.0
        return abs(target - viewport.start * scale) >= threshold ? anchor : nil
    }
}

struct TimelineDrawingPlot: Identifiable {
    let id: Int
    let bounds: ClosedRange<Double>

    static func visible(in documentWidth: Double, viewportWidth: Double, scale: Double,
                        measured: TimelineVisibleRange, focus: TimelineFocus?) -> [Self] {
        let overscan = 48.0
        func plot(at start: Double) -> ClosedRange<Double> {
            let left = min(max(0, documentWidth - viewportWidth), max(0, start))
            return max(0, floor(left - overscan))...min(documentWidth, ceil(left + viewportWidth + overscan))
        }

        let measuredScale = measured.pointsPerSecond > 0 ? measured.pointsPerSecond : scale
        let current = plot(at: measured.duration > 0 ? measured.start * measuredScale : 0)
        guard let focus, focus.scale == scale else { return [Self(id: 0, bounds: current)] }

        // Cover both native scroll positions while AppKit moves to the zoom anchor.
        let target = plot(at: focus.offset(at: scale, viewportWidth: viewportWidth, documentWidth: documentWidth))
        if current.overlaps(target) {
            let lower = min(current.lowerBound, target.lowerBound)
            let upper = max(current.upperBound, target.upperBound)
            return [Self(id: 0, bounds: lower...upper)]
        }
        return [Self(id: 0, bounds: target), Self(id: 1, bounds: current)]
    }
}

extension View {
    @MainActor
    func timelineWheelZoom(scale: Binding<Double>, limits: ClosedRange<Double>, focus: TimelineFocus?,
                           documentWidth: ((Double) -> Double)? = nil,
                           onZoom: ((TimelineFocus) -> Void)? = nil,
                           onViewportChange: ((TimelineVisibleRange) -> Void)? = nil) -> some View {
        background {
            GeometryReader { geometry in
                TimelineWheelBridge(scale: scale, limits: limits, focus: focus,
                                    documentWidth: documentWidth,
                                    onZoom: onZoom,
                                    onViewportChange: onViewportChange)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @MainActor
    func trackHeightWheel(height: Binding<Double>, limits: ClosedRange<Double>) -> some View {
        background {
            TrackHeightWheelBridge(height: height, limits: limits)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct TrackHeightWheelBridge: NSViewRepresentable {
    let height: Binding<Double>
    let limits: ClosedRange<Double>

    func makeNSView(context: Context) -> TrackHeightWheelView {
        let view = TrackHeightWheelView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: TrackHeightWheelView, context: Context) {
        view.height = height
        view.limits = limits
    }

    static func dismantleNSView(_ view: TrackHeightWheelView, coordinator: Void) {
        view.stopMonitoring()
    }
}

private final class TrackHeightWheelView: NSView {
    var height: Binding<Double>?
    var limits = TimelineZoom.trackHeightLimits
    private var monitor: Any?
    private let updates = TimelineFrameUpdates()
    private var pendingHeight: Double?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return resizeIfOverHeader(event)
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pendingHeight = nil
        updates.cancel()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func resizeIfOverHeader(_ event: NSEvent) -> NSEvent? {
        guard let window, let height, window.isKeyWindow, window.attachedSheet == nil,
              NSApp.modalWindow == nil, event.modifierFlags.intersection([.option, .shift, .command, .control]).isEmpty
        else { return event }
        let point: NSPoint
        if event.window === window {
            point = event.locationInWindow
        } else if event.window == nil {
            point = window.convertPoint(fromScreen: event.locationInWindow)
        } else {
            return event
        }
        let delta = Double(event.scrollingDeltaY)
        guard visibleRect.contains(convert(point, from: nil)), delta.isFinite,
              abs(delta) > abs(event.scrollingDeltaX) else { return event }
        guard event.momentumPhase.isEmpty else { return nil }
        let amount = event.hasPreciseScrollingDeltas ? delta * 0.6 : delta * 6
        let current = pendingHeight ?? height.wrappedValue
        let proposed = min(limits.upperBound, max(limits.lowerBound, current + amount))
        if proposed != current {
            pendingHeight = proposed
            updates.submit { [weak self] in self?.applyPendingHeight() }
        }
        return nil
    }

    private func applyPendingHeight() {
        guard let proposed = pendingHeight, let height else { return }
        pendingHeight = nil
        guard proposed != height.wrappedValue else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { height.wrappedValue = proposed }
    }
}

private struct TimelineWheelBridge: NSViewRepresentable {
    let scale: Binding<Double>
    let limits: ClosedRange<Double>
    let focus: TimelineFocus?
    let documentWidth: ((Double) -> Double)?
    let onZoom: ((TimelineFocus) -> Void)?
    let onViewportChange: ((TimelineVisibleRange) -> Void)?

    func makeNSView(context: Context) -> TimelineWheelView {
        let view = TimelineWheelView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: TimelineWheelView, context: Context) {
        nsView.scale = scale
        nsView.limits = limits
        nsView.documentWidth = documentWidth
        nsView.onZoom = onZoom
        nsView.updateViewportCallback(onViewportChange)
        nsView.reveal(focus)
    }

    static func dismantleNSView(_ nsView: TimelineWheelView, coordinator: Void) {
        nsView.stopMonitoring()
    }
}

private final class TimelineWheelView: NSView {
    private enum Position {
        case pointer(time: Double, viewportX: Double)
        case focus(TimelineFocus)

        func start(at scale: Double, viewportWidth: Double, documentWidth: Double) -> Double {
            switch self {
            case .pointer(let time, let x):
                return min(max(0, documentWidth - viewportWidth), max(0, time * scale - x))
            case .focus(let focus):
                return focus.offset(at: scale, viewportWidth: viewportWidth, documentWidth: documentWidth)
            }
        }
    }

    private struct Placement {
        let position: Position
        let scale: Double?
        var retries = 0
    }

    private struct WheelChange {
        let scroll: NSScrollView
        let placement: Placement
        let viewportWidth: Double
    }

    private enum ScrollAxis { case horizontal, vertical }

    var scale: Binding<Double>?
    var limits: ClosedRange<Double> = 5...72
    var documentWidth: ((Double) -> Double)?
    var onZoom: ((TimelineFocus) -> Void)?
    private var monitor: Any?
    private let zoomUpdates = TimelineFrameUpdates()
    private var pendingWheelChange: WheelChange?
    private var placement: Placement?
    private weak var placementScroll: NSScrollView?
    private var placingViewport = false
    private var lastFocus: UUID?
    private var wheelAxis: ScrollAxis?
    private var suppressMomentum = false
    private var viewportCallback: ((TimelineVisibleRange) -> Void)?
    private weak var observedClip: NSClipView?
    private weak var observedDocument: NSView?
    private var viewportObservers: [NSObjectProtocol] = []
    private var viewportUpdateScheduled = false
    private var lastViewport: TimelineVisibleRange?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func updateViewportCallback(_ callback: ((TimelineVisibleRange) -> Void)?) {
        viewportCallback = callback
        scheduleViewportUpdate()
    }

    func reveal(_ focus: TimelineFocus?) {
        guard let focus, lastFocus != focus.id, focus.time.isFinite else { return }
        lastFocus = focus.id
        zoomUpdates.cancel()
        pendingWheelChange = nil
        placementScroll = nil
        placement = Placement(position: .focus(focus), scale: focus.scale)
        placeReadyZoom()
        scheduleViewportUpdate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resetMonitoring()
        guard window != nil else { return }
        scheduleViewportUpdate()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            guard let self else { return event }
            return self.handleZoom(event)
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { stopViewportObservation() }
        scheduleViewportUpdate()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeReadyZoom()
        scheduleViewportUpdate()
    }

    func stopMonitoring() {
        resetMonitoring()
        placement = nil
    }

    private func resetMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        zoomUpdates.cancel()
        pendingWheelChange = nil
        placementScroll = nil
        wheelAxis = nil
        suppressMomentum = false
        stopViewportObservation()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        for observer in viewportObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func handleZoom(_ event: NSEvent) -> NSEvent? {
        guard let window,
              window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
        let modifiers = event.modifierFlags.intersection([.option, .shift, .command, .control])
        guard modifiers.isEmpty else {
            wheelAxis = nil
            suppressMomentum = false
            return event
        }

        let windowPoint: NSPoint
        if event.window === window {
            windowPoint = event.locationInWindow
        } else if event.window == nil, window.isKeyWindow {
            windowPoint = window.convertPoint(fromScreen: event.locationInWindow)
        } else {
            return event
        }

        guard let scroll = timelineScrollView(at: windowPoint),
              scroll.contentView.visibleRect.contains(scroll.contentView.convert(windowPoint, from: nil)) else { return event }
        switch event.type {
        case .scrollWheel:
            if !event.momentumPhase.isEmpty { return suppressMomentum ? nil : event }
            guard let delta = wheelDelta(event) else { return event }
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.005 : 0.10
            zoom(by: exp(min(0.20, max(-0.20, delta * sensitivity))), at: windowPoint, in: scroll)
        case .magnify:
            let change = Double(event.magnification)
            guard change.isFinite, change != 0, !event.phase.contains(.cancelled) else { return event }
            // AppKit reports incremental magnification.
            zoom(by: min(1.25, max(0.8, 1 + change)), at: windowPoint, in: scroll)
        default:
            return event
        }
        return nil
    }

    private func wheelDelta(_ event: NSEvent) -> Double? {
        let vertical = Double(event.scrollingDeltaY)
        let horizontal = Double(event.scrollingDeltaX)
        guard vertical.isFinite, horizontal.isFinite else { return nil }
        let phased = event.hasPreciseScrollingDeltas && !event.phase.isEmpty
        if phased {
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                wheelAxis = nil
                suppressMomentum = false
            }
            if wheelAxis == nil, max(abs(vertical), abs(horizontal)) >= 0.5 {
                wheelAxis = abs(vertical) > abs(horizontal) ? .vertical : .horizontal
                suppressMomentum = wheelAxis == .vertical
            }
            let zooming = wheelAxis == .vertical
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { wheelAxis = nil }
            return zooming ? (event.phase.contains(.cancelled) ? 0 : vertical) : nil
        }
        let zooming = abs(vertical) > abs(horizontal)
        suppressMomentum = zooming
        return zooming ? vertical : nil
    }

    private func zoom(by factor: Double, at windowPoint: NSPoint, in scroll: NSScrollView) {
        guard let scale, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let viewportWidth = Double(clip.bounds.width)
        guard viewportWidth > 0 else { return }
        let viewportX = Double(clip.convert(windowPoint, from: nil).x - clip.bounds.minX)
        let pending = pendingWheelChange.flatMap { $0.scroll === scroll ? $0.placement : nil }
        let active = placementScroll === scroll || placementScroll == nil ? placement : nil
        // Accumulate each event against its own pointer and the predicted document origin.
        let previous = pending ?? active
        let currentScale = previous?.scale ?? scale.wrappedValue
        guard currentScale.isFinite, currentScale > 0 else { return }
        let nextScale = min(limits.upperBound, max(limits.lowerBound, currentScale * factor))
        guard abs(nextScale - currentScale) > 0.0001 else { return }
        let currentWidth = documentWidth?(currentScale) ?? Double(document.frame.width)
        let startingX = previous?.position.start(at: currentScale, viewportWidth: viewportWidth, documentWidth: currentWidth)
            ?? Double(clip.bounds.minX - document.frame.minX)
        let clampedX = min(max(0, currentWidth - viewportWidth), max(0, startingX))
        let focusTime = max(0, (clampedX + viewportX) / currentScale)
        let placement = Placement(position: .pointer(time: focusTime, viewportX: viewportX), scale: nextScale)
        pendingWheelChange = WheelChange(scroll: scroll, placement: placement, viewportWidth: viewportWidth)
        zoomUpdates.submit { [weak self] in self?.applyWheelZoom() }
    }

    private func applyWheelZoom() {
        guard let change = pendingWheelChange else { return }
        pendingWheelChange = nil
        guard let window, change.scroll.window === window, let scale,
              let nextScale = change.placement.scale,
              case let .pointer(focusTime, viewportX) = change.placement.position else { return }
        placement = change.placement
        placementScroll = change.scroll
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            onZoom?(TimelineFocus(time: focusTime, scale: nextScale, viewportFraction: viewportX / change.viewportWidth))
            if scale.wrappedValue != nextScale { scale.wrappedValue = nextScale }
        }
        scheduleViewportUpdate()
    }

    private func scheduleViewportUpdate(after delay: Double = 0) {
        guard (placement != nil || viewportCallback != nil), window != nil, !viewportUpdateScheduled else { return }
        viewportUpdateScheduled = true
        let update = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.viewportUpdateScheduled = false
            self.updateViewport()
        }
        if delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: update) }
        else { DispatchQueue.main.async(execute: update) }
    }

    private func updateViewport() {
        guard let scale = scale?.wrappedValue, scale.isFinite, scale > 0, window != nil else { return }
        let visible = visibleRect
        let point = convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
        guard let scroll = placementScroll ?? timelineScrollView(at: point), var document = scroll.documentView else {
            retryPlacement()
            return
        }
        var completedPlacement = false
        if let placement {
            let scaleMatches = placement.scale.map { abs($0 - scale) < 0.0001 } ?? true
            if scaleMatches, !documentMatches(placement, document: document) {
                scroll.layoutSubtreeIfNeeded()
                guard let laidOutDocument = scroll.documentView else {
                    retryPlacement()
                    return
                }
                document = laidOutDocument
            }
            if !scaleMatches || !documentMatches(placement, document: document) {
                // Don't pair a new scale with the origin from the old scroll geometry.
                if retryPlacement() { return }
            }
            self.placement = nil
            placementScroll = nil
            if scaleMatches {
                place(placement, at: scale, in: scroll, document: document)
                completedPlacement = true
            }
        }
        let clip = scroll.contentView
        observeViewport(clip, document: document)
        guard let callback = viewportCallback else { return }
        let width = Double(clip.bounds.width) / scale
        let start = Double(clip.bounds.minX - document.frame.minX) / scale
        guard width.isFinite, width > 0, start.isFinite else { return }
        let next = TimelineVisibleRange(start: max(0, start), duration: width, pointsPerSecond: scale)
        // A no-op reveal still needs to clear the caller's pending focus.
        if !completedPlacement, let lastViewport,
           lastViewport.pointsPerSecond == next.pointsPerSecond,
           abs(lastViewport.start - next.start) * scale < 0.5,
           abs(lastViewport.duration - next.duration) * scale < 0.5 { return }
        lastViewport = next
        callback(next)
    }

    private func documentMatches(_ placement: Placement, document: NSView) -> Bool {
        guard let expected = placement.scale.flatMap({ documentWidth?($0) }) else { return true }
        return abs(document.frame.width - expected) <= max(1, expected.ulp * 16)
    }

    private func placeReadyZoom() {
        // Apply the anchor during native layout, before AppKit presents its temporary clamped origin.
        // Keep the viewport callback deferred so SwiftUI state isn't changed from layout.
        guard !placingViewport, let placement, let targetScale = placement.scale,
              let scale = scale?.wrappedValue, abs(targetScale - scale) < 0.0001,
              let scroll = placementScroll ?? observedClip?.enclosingScrollView,
              let document = scroll.documentView, documentMatches(placement, document: document) else { return }
        place(placement, at: scale, in: scroll, document: document)
    }

    private func place(_ placement: Placement, at scale: Double, in scroll: NSScrollView, document: NSView) {
        let clip = scroll.contentView
        let offset = placement.position.start(at: scale, viewportWidth: Double(clip.bounds.width),
                                              documentWidth: Double(document.frame.width))
        let origin = document.frame.minX + offset
        guard !placingViewport, abs(clip.bounds.minX - origin) > 0.25 else { return }
        placingViewport = true
        defer { placingViewport = false }
        scrollTimeline(scroll, to: origin)
    }

    @discardableResult
    private func retryPlacement() -> Bool {
        guard let retries = placement?.retries, retries < 8 else { return false }
        placement?.retries += 1
        scheduleViewportUpdate(after: 0.006)
        return true
    }

    private func observeViewport(_ clip: NSClipView, document: NSView) {
        guard observedClip !== clip || observedDocument !== document else { return }
        stopViewportObservation()
        observedClip = clip
        observedDocument = document
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        document.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        let sources: [(Notification.Name, NSView)] = [
            (NSView.boundsDidChangeNotification, clip),
            (NSView.frameDidChangeNotification, clip),
            (NSView.frameDidChangeNotification, document)
        ]
        viewportObservers = sources.map { name, view in
            center.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                self?.placeReadyZoom()
                self?.scheduleViewportUpdate()
            }
        }
    }

    private func stopViewportObservation() {
        for observer in viewportObservers { NotificationCenter.default.removeObserver(observer) }
        viewportObservers.removeAll()
        observedClip = nil
        observedDocument = nil
        lastViewport = nil
    }

    private func timelineScrollView(at windowPoint: NSPoint) -> NSScrollView? {
        func leadsTimeline(_ scroll: NSScrollView) -> Bool {
            guard let document = scroll.documentView else { return false }
            // The outer vertical scroller also contains the fixed track-header column.
            let timelineLeading = convert(NSPoint(x: bounds.minX, y: bounds.minY), to: document).x
            return abs(timelineLeading - document.bounds.minX) < 3
        }

        if let scroll = enclosingScrollView, leadsTimeline(scroll) { return scroll }
        // A SwiftUI bridge can be hosted beside the native scroller rather than inside its document.
        guard let content = window?.contentView else { return nil }
        let contentParentPoint = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        var current = content.hitTest(contentParentPoint)
        while let view = current {
            if let scroll = view as? NSScrollView, leadsTimeline(scroll) { return scroll }
            current = view.superview
        }
        return nil
    }

    private func scrollTimeline(_ scroll: NSScrollView, to x: CGFloat) {
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.x = x
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }
}
