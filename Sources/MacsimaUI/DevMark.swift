// SPDX-License-Identifier: GPL-2.0-or-later

#if DEBUG
import SwiftUI

/// Tells the debug app apart from the installed one: a DEV tag in each
/// window's bottom bar and on the Dock icon. Key scripts and UI tests run
/// without it, so the website's screenshots don't show it.
@MainActor
enum DevMark {
    static var isShown: Bool {
        UserDefaults.standard.string(forKey: "MacsimaKeyScript") == nil && !TestGuard.isUITest
    }

    static func badgeDockIcon() {
        guard isShown else { return }
        NSApp.dockTile.badgeLabel = "DEV"
        // Restoring the last session's windows clears the badge: set it again after.
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.dockTile.badgeLabel = "DEV" }
        }
    }
}

struct DevTag: View {
    var body: some View {
        Text(verbatim: "DEV")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.orange, in: Capsule())
            .help(Text(verbatim: "Debug build: \(Bundle.main.bundlePath)"))
            .accessibilityIdentifier("dev-mark")
    }
}
#endif
