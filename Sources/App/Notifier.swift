import Foundation
import UserNotifications

/// Reminders for scheduled recordings. They only appear if SnoopTV isn't running to do the job itself.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var center: UNUserNotificationCenter { .current() }

    func start() { center.delegate = self }

    func ask() { center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    private func ids(_ s: Schedule, _ showing: Schedule.Showing) -> [String] {
        let base = "sched-\(s.id.uuidString)-\(Int(showing.start.timeIntervalSince1970))"
        return [base + "-soon", base + "-late"]
    }

    func sync(_ schedules: [Schedule]) {
        var requests: [UNNotificationRequest] = []
        let now = Date()
        for s in schedules {
            var copy = s
            for _ in 0..<3 {
                guard let next = copy.next(from: now) else { break }
                copy.handled = next.start
                let id = ids(s, next)
                add(&requests, id[0], next.recordFrom.addingTimeInterval(-120), "\(s.title) starts soon",
                    "SnoopTV isn't running. Tap to open it so \(s.channel.name) gets recorded.")
                add(&requests, id[1], next.recordFrom.addingTimeInterval(20), "Not recording \(s.title)",
                    "SnoopTV was closed. Tap to start recording \(s.channel.name) now.")
            }
        }
        let list = requests
        center.getPendingNotificationRequests { [center] old in
            center.removePendingNotificationRequests(withIdentifiers: old.map(\.identifier).filter { $0.hasPrefix("sched-") })
            // iOS keeps at most 64
            for r in list.prefix(60) { center.add(r) }
        }
    }

    private func add(_ out: inout [UNNotificationRequest], _ id: String, _ at: Date, _ title: String, _ body: String) {
        guard at > Date().addingTimeInterval(30) else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at)
        out.append(UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }

    /// SnoopTV is running and will record this itself, so the reminders aren't needed.
    func cancel(_ s: Schedule, _ showing: Schedule.Showing) {
        center.removePendingNotificationRequests(withIdentifiers: ids(s, showing))
        center.removeDeliveredNotifications(withIdentifiers: ids(s, showing))
    }

    func say(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner])
    }
}
