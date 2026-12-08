import AppKit
import SwiftUI

@MainActor
final class SessionCloseAppDelegate: NSObject, NSApplicationDelegate {
    var confirmClose: (() -> Bool)?
    private var askingToClose = false
    private var approvedTermination = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard approvedTermination || requestConfirmation() else { return .terminateCancel }
        approvedTermination = true
        return .terminateNow
    }

    fileprivate func canCloseWindow() -> Bool {
        approvedTermination || requestConfirmation()
    }

    private func requestConfirmation() -> Bool {
        guard !askingToClose else { return false }
        askingToClose = true
        defer { askingToClose = false }
        return confirmClose?() ?? true
    }
}

struct SessionCloseProtection: NSViewRepresentable {
    let appDelegate: SessionCloseAppDelegate

    func makeNSView(context: Context) -> HookView { HookView(appDelegate: appDelegate) }

    func updateNSView(_ view: HookView, context: Context) {
        view.installIfNeeded()
    }

    static func dismantleNSView(_ view: HookView, coordinator: ()) {
        view.restorePreviousDelegate()
    }

    final class HookView: NSView {
        private weak var installedWindow: NSWindow?
        private let delegateProxy: WindowCloseDelegate

        init(appDelegate: SessionCloseAppDelegate) {
            delegateProxy = WindowCloseDelegate(appDelegate: appDelegate)
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installIfNeeded()
        }

        fileprivate func installIfNeeded() {
            if installedWindow !== window { restorePreviousDelegate() }
            guard let window, window.delegate !== delegateProxy else { return }
            installedWindow = window
            delegateProxy.previous = window.delegate
            window.delegate = delegateProxy
        }

        fileprivate func restorePreviousDelegate() {
            if let installedWindow, installedWindow.delegate === delegateProxy {
                installedWindow.delegate = delegateProxy.previous
            }
            installedWindow = nil
            delegateProxy.previous = nil
        }
    }
}

private final class WindowCloseDelegate: NSObject, NSWindowDelegate {
    // AppKit asks NSObject about optional delegate selectors independently of Swift actor annotations.
    nonisolated(unsafe) weak var previous: NSWindowDelegate?
    private weak var appDelegate: SessionCloseAppDelegate?

    init(appDelegate: SessionCloseAppDelegate) {
        self.appDelegate = appDelegate
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard previous?.windowShouldClose?(sender) != false else { return false }
        return appDelegate?.canCloseWindow() ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || previous?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if previous?.responds(to: selector) == true { return previous }
        return super.forwardingTarget(for: selector)
    }
}
