import AppKit
import SwiftUI

/// Sizes the "Agent Sweeper" window for its content (DESIGN §7): while onboarding runs the window is
/// fixed to the onboarding size (912×632, plus the dev banner) and cannot be resized or zoomed; once
/// onboarding finishes it becomes resizable again and opens at the main window's default 1232×752.
struct OnboardingWindowSizer: NSViewRepresentable {
    /// The onboarding content's size, or nil for the main window.
    let onboardingSize: CGSize?

    static let mainDefault = NSSize(width: 1232, height: 752)
    /// What was last applied to the window; shared because each branch of `AppRoot` has its own view.
    @MainActor private static var applied: CGSize?? = .none

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        let target = onboardingSize
        // The view is attached to its window only after this pass.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if let size = target {
                guard size.width > 0, size.height > 0, Self.applied != .some(size) else { return }
                Self.applied = .some(size)
                window.styleMask.remove(.resizable)
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                window.setContentSize(size)
                window.center()
            } else {
                guard Self.applied != .some(nil) else { return }
                let wasOnboarding = Self.applied != nil
                Self.applied = .some(nil)
                window.styleMask.insert(.resizable)
                window.standardWindowButton(.zoomButton)?.isEnabled = true
                // Only when leaving onboarding: otherwise keep the size macOS restored.
                if wasOnboarding {
                    window.setContentSize(Self.mainDefault)
                    window.center()
                }
            }
        }
    }
}
