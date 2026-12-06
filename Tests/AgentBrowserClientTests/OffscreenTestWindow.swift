#if os(macOS)
import AppKit

/// A window far off screen, so tests' pages render (and get animation
/// frames) without windows appearing on the screen of whoever runs them.
final class OffscreenTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @MainActor
    static func showing(_ view: NSView, size: NSSize) -> NSWindow {
        let origin = NSPoint(x: -30_000, y: -30_000)
        let w = OffscreenTestWindow(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless],
                                    backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        w.contentView = view
        w.setFrameOrigin(origin)
        w.orderFrontRegardless()
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: w)
        return w
    }
}
#endif
