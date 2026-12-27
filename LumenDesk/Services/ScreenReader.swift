#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Says something aloud for people using VoiceOver, for results that appear
/// somewhere other than where their focus is.
enum ScreenReader {
    @MainActor
    static func announce(_ message: String) {
        #if os(macOS)
        guard let window = NSApp?.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
        #else
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }
}
