import Foundation

struct Schedule: Codable, Identifiable, Hashable {
    enum Repeats: String, Codable, CaseIterable, Identifiable {
        case once, daily, weekdays, weekly
        var id: String { rawValue }
        var label: String {
            switch self {
            case .once: return "Once"
            case .daily: return "Every day"
            case .weekdays: return "Monday to Friday"
            case .weekly: return "Every week"
            }
        }
    }

    var id = UUID()
    var channel: Channel
    var title: String
    var start: Date
    var end: Date
    var repeats: Repeats = .once
    var minutesBefore = 1
    var minutesAfter = 5
    var enabled = true
    /// Broadcast start of the last showing that was recorded, stopped or missed, so it isn't started twice.
    var handled: Date?

    struct Showing: Hashable {
        /// Broadcast start, used as this showing's identity
        var start: Date
        /// When recording starts and stops, with the extra minutes added
        var recordFrom: Date
        var recordUntil: Date
    }

    private func showing(at s: Date) -> Showing {
        Showing(start: s, recordFrom: s.addingTimeInterval(Double(-minutesBefore * 60)),
                recordUntil: s.addingTimeInterval(end.timeIntervalSince(start) + Double(minutesAfter * 60)))
    }

    /// The showing that's on now or next, ignoring any already dealt with. Keeps the same clock time across DST changes.
    func next(from now: Date, calendar: Calendar = .current) -> Showing? {
        guard enabled, end > start else { return nil }
        func usable(_ s: Showing) -> Bool { s.recordUntil > now && (handled.map { s.start > $0 } ?? true) }

        if repeats == .once {
            let s = showing(at: start)
            return usable(s) ? s : nil
        }
        let time = calendar.dateComponents([.hour, .minute, .second], from: start)
        let weekday = calendar.component(.weekday, from: start)
        let today = calendar.startOfDay(for: max(now, start))
        for offset in -2...15 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let at = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day),
                  at >= start.addingTimeInterval(-1) else { continue }
            let wd = calendar.component(.weekday, from: at)
            if repeats == .weekly && wd != weekday { continue }
            if repeats == .weekdays && (wd == 1 || wd == 7) { continue }
            let s = showing(at: at)
            if usable(s) { return s }
        }
        return nil
    }
}
