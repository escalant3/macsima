// SPDX-License-Identifier: GPL-2.0-or-later
//
// When to notify is modelled on wxMaxima's Worksheet::SetNotification and its callers.

import AppKit
import UserNotifications

/// News about an evaluation, for a user who is in another app.
enum EvaluationNotice: Equatable {
    case question, debugger, failed, finished

    var text: String {
        switch self {
        case .question: String(localized: "Maxima is asking a question.")
        case .debugger: String(localized: "Maxima stopped in the debugger.", comment: "Notification")
        case .failed: String(localized: "The evaluation ended with an error.", comment: "Notification")
        case .finished: String(localized: "The evaluation is finished.", comment: "Notification")
        }
    }
}

/// Posts macOS notifications, one per worksheet at a time; a click shows the
/// worksheet, at its question when one waits. macOS asks for permission at
/// the first one. Without permission the Dock icon still bounces once.
@MainActor
final class EvaluationNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = EvaluationNotifier()

    /// Not in tests and key scripts, which must not bring up the permission
    /// prompt, nor outside an app bundle, where the notification centre traps.
    private let center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleURL.pathExtension == "app", AppSettings.store === UserDefaults.standard else { return nil }
        return .current()
    }()
    private var activeObserver: NSObjectProtocol?

    private override init() {
        super.init()
        center?.delegate = self
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.center?.removeAllDeliveredNotifications() }
        }
    }

    func post(_ notice: EvaluationNotice, for controller: WorksheetController) {
        guard let center else { return }
        NSApp.requestUserAttention(.informationalRequest)
        let title = controller.window?.title ?? "Macsima"
        let id = controller.notificationID
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true, !NSApp.isActive else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = notice.text
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            guard let controller = WorksheetController.all.first(where: { $0.notificationID == id }) else { return }
            NSApp.activate()
            controller.window?.makeKeyAndOrderFront(nil)
            if controller.asking != nil { controller.followEvaluation() }
        }
    }
}
