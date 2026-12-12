import SwiftUI

/// A meeting / appointment from the Exchange calendar.
struct CalendarEvent: Identifiable, Hashable, Sendable {
    enum Status: String, Sendable { case free = "Free", tentative = "Tentative", busy = "Busy", oof = "OOF", elsewhere = "WorkingElsewhere", noData = "NoData" }

    let id: String
    var subject: String
    var start: Date
    var end: Date
    var location: String
    var isAllDay: Bool
    var status: Status
    var organizer: MailAddress?
    /// Organizer / Accept / Tentative / Decline / NoResponseReceived / Unknown
    var response: String
    var isCancelled: Bool
    var isMeeting: Bool

    var title: String { subject.isEmpty ? "(no title)" : subject }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var isDeclined: Bool { isCancelled || response == "Decline" }
    var needsAnswer: Bool { isMeeting && response == "NoResponseReceived" }
    /// Blocks time (shown solid, counted as busy).
    var blocksTime: Bool { !isDeclined && status != .free }

    /// Teams / Zoom / Meet link hidden in the location.
    var joinURL: URL? {
        guard let match = location.firstMatch(of: /https?:\/\/\S+/) else { return nil }
        return URL(string: String(match.0))
    }

    /// Stable pastel color per meeting title.
    var color: EmailColor {
        let palette: [EmailColor] = [.sky, .purple, .green, .orange, .blue, .yellow, .red]
        let hash = title.unicodeScalars.reduce(5381) { ($0 &* 33 &+ Int($1.value)) & 0xFFFFFF }
        return palette[hash % palette.count]
    }

    var timeText: String {
        if isAllDay { return L("All day") }
        return "\(start.text(date: .omitted, time: .shortened)) – \(end.text(date: .omitted, time: .shortened))"
    }
}

/// One line of "Top 3 today".
struct FocusItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var done = false
}

/// Calendar events (cached per week) + the user's daily focus list.
@Observable @MainActor
final class PlannerStore {
    @ObservationIgnored weak var mail: MailStore?

    private(set) var events: [CalendarEvent] = []
    private(set) var loadedWeeks: Set<Date> = []
    private(set) var loading = false
    var error: String?

    /// "yyyy-MM-dd" → items. Saved on the device.
    var focus: [String: [FocusItem]] {
        didSet { if let data = try? JSONEncoder().encode(focus) { UserDefaults.standard.set(data, forKey: Self.focusKey) } }
    }

    private static let focusKey = "plannerFocus"
    private let cal = Calendar.current

    init(mail: MailStore) {
        self.mail = mail
        if let data = UserDefaults.standard.data(forKey: Self.focusKey),
           let saved = try? JSONDecoder().decode([String: [FocusItem]].self, from: data) {
            // Keep only the last 60 days.
            let cutoff = Self.key(Calendar.current.date(byAdding: .day, value: -60, to: .now)!)
            focus = saved.filter { $0.key >= cutoff }
        } else {
            focus = [:]
        }
    }

    static func key(_ day: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func weekStart(_ day: Date) -> Date {
        cal.dateInterval(of: .weekOfYear, for: day)?.start ?? cal.startOfDay(for: day)
    }

    func days(ofWeek day: Date) -> [Date] {
        let start = weekStart(day)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    /// Events touching this day, sorted.
    func events(on day: Date) -> [CalendarEvent] {
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        return events.filter { e in
            e.isAllDay ? (e.start < end && e.end > start && cal.startOfDay(for: e.start) <= start)
                       : (e.start < end && e.end > start)
        }
        .sorted { $0.start < $1.start }
    }

    /// Loads the week (and its neighbours in the background).
    func load(weekOf day: Date, force: Bool = false) async {
        let week = weekStart(day)
        guard force || !loadedWeeks.contains(week), let mail else { return }
        let end = cal.date(byAdding: .day, value: 7, to: week)!
        loading = true
        defer { loading = false }
        do {
            let fresh = try await mail.calendarEvents(from: week, to: end)
            // Replace this week's events; keep others (dedupe events spanning two weeks).
            let freshIDs = Set(fresh.map(\.id))
            events = events.filter { !($0.start >= week && $0.start < end) && !freshIDs.contains($0.id) } + fresh
            loadedWeeks.insert(week)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A meeting happening now or starting within `window` (for the line on Home).
    /// One starting in ≤10 min wins over one already running.
    func upcoming(within window: TimeInterval = 3 * 3600, now: Date = .now) -> CalendarEvent? {
        let relevant = events.filter { !$0.isAllDay && !$0.isDeclined && $0.end > now && $0.start < now.addingTimeInterval(window) }
        let next = relevant.filter { $0.start > now }.min { $0.start < $1.start }
        let running = relevant.filter { $0.start <= now }.min { $0.end < $1.end }
        if let next, next.start.timeIntervalSince(now) <= 600 { return next }
        return running ?? next
    }

    func reload(_ day: Date) async {
        loadedWeeks.removeAll()
        await load(weekOf: day, force: true)
    }

    // MARK: Focus

    func focusItems(_ day: Date) -> [FocusItem] {
        var items = focus[Self.key(day)] ?? []
        while items.count < 3 { items.append(FocusItem()) }
        return items
    }

    func setFocus(_ items: [FocusItem], for day: Date) {
        let trimmed = items.filter { !$0.text.isEmpty || $0.done }
        focus[Self.key(day)] = trimmed.isEmpty ? nil : items
    }
}

// MARK: - Day maths

enum DayPlan {
    /// Free gaps between busy events inside working hours (≥ 30 min).
    static func freeSlots(_ events: [CalendarEvent], on day: Date, from startHour: Int = 9, to endHour: Int = 18) -> [DateInterval] {
        let cal = Calendar.current
        guard let dayStart = cal.date(bySettingHour: startHour, minute: 0, second: 0, of: day),
              let dayEnd = cal.date(bySettingHour: endHour, minute: 0, second: 0, of: day) else { return [] }
        var cursor = cal.isDateInToday(day) ? max(dayStart, roundedUp(.now)) : dayStart
        var gaps: [DateInterval] = []
        for e in events where !e.isAllDay && e.blocksTime && e.end > cursor && e.start < dayEnd {
            if e.start.timeIntervalSince(cursor) >= 30 * 60 {
                gaps.append(DateInterval(start: cursor, end: e.start))
            }
            cursor = max(cursor, e.end)
        }
        if dayEnd.timeIntervalSince(cursor) >= 30 * 60 { gaps.append(DateInterval(start: cursor, end: dayEnd)) }
        return gaps
    }

    /// Next quarter hour.
    static func roundedUp(_ date: Date) -> Date {
        let t = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (t / 900).rounded(.up) * 900)
    }

    static func busyTime(_ events: [CalendarEvent]) -> TimeInterval {
        // Merge overlaps so double-booked time isn't counted twice.
        let ranges = events.filter { !$0.isAllDay && $0.blocksTime }.map { ($0.start, $0.end) }.sorted { $0.0 < $1.0 }
        var total: TimeInterval = 0
        var current: (Date, Date)?
        for r in ranges {
            if let c = current, r.0 <= c.1 { current = (c.0, max(c.1, r.1)) }
            else { if let c = current { total += c.1.timeIntervalSince(c.0) }; current = r }
        }
        if let c = current { total += c.1.timeIntervalSince(c.0) }
        return total
    }

    /// Side-by-side columns for overlapping events: id → (column, columnCount).
    static func columns(_ events: [CalendarEvent]) -> [String: (Int, Int)] {
        var result: [String: (Int, Int)] = [:]
        var clusterEnd = Date.distantPast
        var columnEnds: [Date] = []
        var assigned: [(String, Int)] = []

        func flush() {
            for (id, col) in assigned { result[id] = (col, columnEnds.count) }
            columnEnds = []; assigned = []; clusterEnd = .distantPast
        }
        for e in events.sorted(by: { $0.start < $1.start }) {
            if !assigned.isEmpty && e.start >= clusterEnd { flush() }
            // Very short events still take some room on screen.
            let end = max(e.end, e.start.addingTimeInterval(20 * 60))
            if let free = columnEnds.firstIndex(where: { $0 <= e.start }) {
                columnEnds[free] = end
                assigned.append((e.id, free))
            } else {
                columnEnds.append(end)
                assigned.append((e.id, columnEnds.count - 1))
            }
            clusterEnd = max(clusterEnd, end)
        }
        flush()
        return result
    }

    static func durationText(_ t: TimeInterval) -> String {
        let minutes = Int(t / 60)
        let h = minutes / 60, m = minutes % 60
        let hs = L("h"), ms = L("m")
        if h == 0 { return "\(m)\(ms)" }
        return m == 0 ? "\(h)\(hs)" : "\(h)\(hs) \(m)\(ms)"
    }
}
