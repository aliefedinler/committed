// Today's plan and the two things that judge it:
//   Pace  - the to-do list against the clock and your real focus rate. Honest
//           numbers ("At this pace you finish 3 of 7"), never insults.
//   Drift - running away from the work on the Mac itself: sitting in a
//           distracting app, or hopping between apps without landing anywhere.
//           Uses only the frontmost app's name (no Accessibility permission).
// Pure Foundation so tests can drive it.
import Foundation

struct TodoTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var estimateMin: Int
    var spentSec: Double = 0
    var done = false
    var doneAt: Date?
    var created = Date()
    /// Not for this sitting: sits in "Later today" until picked or its time comes.
    var later = false
    /// Optional start time today (from Notion or set by you); a reminder fires then.
    var at: Date?
    /// The Notion page this came from, so syncs update instead of duplicate.
    var notionID: String?

    init(title: String, estimateMin: Int, spentSec: Double = 0, done: Bool = false, doneAt: Date? = nil,
         later: Bool = false, at: Date? = nil, notionID: String? = nil) {
        self.title = title; self.estimateMin = estimateMin; self.spentSec = spentSec
        self.done = done; self.doneAt = doneAt; self.later = later; self.at = at; self.notionID = notionID
    }

    // Tolerant decoding: tasks saved by older versions lack the newer keys.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        estimateMin = try c.decodeIfPresent(Int.self, forKey: .estimateMin) ?? 30
        spentSec = try c.decodeIfPresent(Double.self, forKey: .spentSec) ?? 0
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        doneAt = try c.decodeIfPresent(Date.self, forKey: .doneAt)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        later = try c.decodeIfPresent(Bool.self, forKey: .later) ?? false
        at = try c.decodeIfPresent(Date.self, forKey: .at)
        notionID = try c.decodeIfPresent(String.self, forKey: .notionID)
    }

    /// Minutes still needed. A task past its estimate still needs something,
    /// so it never counts as zero until it's ticked off.
    var remainingMin: Int { done ? 0 : max(5, estimateMin - Int(spentSec / 60)) }
    var progress: Double { estimateMin <= 0 ? 0 : min(1, spentSec / Double(estimateMin * 60)) }
    var overEstimate: Bool { !done && spentSec > Double(estimateMin * 60) }
}

/// Totals for one calendar day, across every session.
struct DayLog: Codable {
    var day: String
    var focused: Double = 0
    var distracted: Double = 0
    var apps: [String: Double] = [:]
    var switches = 0
    var celebrated = 0
    /// Looking at the screen with no input and not confirmed as work (left it running, zoned out).
    var idle: Double = 0

    init(day: String, focused: Double = 0, distracted: Double = 0) {
        self.day = day; self.focused = focused; self.distracted = distracted
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        focused = try c.decodeIfPresent(Double.self, forKey: .focused) ?? 0
        distracted = try c.decodeIfPresent(Double.self, forKey: .distracted) ?? 0
        apps = try c.decodeIfPresent([String: Double].self, forKey: .apps) ?? [:]
        switches = try c.decodeIfPresent(Int.self, forKey: .switches) ?? 0
        celebrated = try c.decodeIfPresent(Int.self, forKey: .celebrated) ?? 0
        idle = try c.decodeIfPresent(Double.self, forKey: .idle) ?? 0
    }

    static func key(_ d: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    /// Share of watched time actually focused; a realistic default until there's data.
    var focusRatio: Double { focused + distracted < 600 ? 0.75 : focused / (focused + distracted) }
}

struct Pace: Equatable {
    enum Level { case empty, clear, onPace, behind, wayBehind, overtime }
    var level: Level
    var open = 0
    var fits = 0
    var doneToday = 0
    var workMin = 0
    var capacityMin = 0
    var minutesLeft = 0
    var focusPct = 100
    var headline = ""
    var detail = ""

    /// Walk the open tasks in order and count how many fit in the focus you
    /// realistically have left: minutes until `end`, times your focus rate.
    static func compute(tasks: [TodoTask], now: Date, end: Date, focusRatio: Double) -> Pace {
        let open = tasks.filter { !$0.done }
        let doneToday = tasks.filter { $0.done && ($0.doneAt.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false) }.count
        let minutesLeft = max(0, Int(end.timeIntervalSince(now) / 60))
        let ratio = min(1, max(0.1, focusRatio))
        let capacity = Int(Double(minutesLeft) * ratio)
        var used = 0, fits = 0
        for t in open {
            guard used + t.remainingMin <= capacity else { break }
            used += t.remainingMin; fits += 1
        }
        let work = open.reduce(0) { $0 + $1.remainingMin }
        var p = Pace(level: .empty, open: open.count, fits: fits, doneToday: doneToday, workMin: work,
                     capacityMin: capacity, minutesLeft: minutesLeft, focusPct: Int((ratio * 100).rounded()))
        let endStr = Pace.clock(end)
        let focusNote = p.focusPct < 85 ? " at your \(p.focusPct)% focus" : ""

        if open.isEmpty {
            p.level = doneToday > 0 ? .clear : .empty
            p.headline = doneToday > 0 ? "List cleared." : "No plan yet."
            p.detail = doneToday > 0
                ? "\(doneToday) done today. That's real. Stop, or add the next thing."
                : "Add what has to get done today, with a time guess for each."
        } else if minutesLeft == 0 {
            p.level = .overtime
            p.headline = "Past \(endStr). \(open.count) still open."
            p.detail = "Finish the one you're on, or move the rest to tomorrow. Both are fine. Drifting isn't."
        } else if fits == open.count {
            p.level = .onPace
            p.headline = open.count == 1 ? "On pace. One left." : "On pace for all \(open.count)."
            p.detail = "\(Pace.hm(work)) of work, \(Pace.hm(capacity)) of real focus before \(endStr)\(focusNote). Keep it."
        } else {
            p.level = fits * 2 >= open.count ? .behind : .wayBehind
            p.headline = "At this pace you finish \(fits) of \(open.count)."
            p.detail = "\(Pace.hm(work)) of work, \(Pace.hm(capacity)) of real focus left\(focusNote). "
                + (p.level == .behind ? "Pick one and start." : "Cut the list or guard your focus. Pick the one that matters most and start.")
        }
        return p
    }

    static func hm(_ m: Int) -> String { m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m") }
    /// 12-hour US style: "7 PM", "6:30 PM", "12 AM".
    static func clock(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return clock(hour: c.hour!, minute: c.minute!)
    }
    static func clock(hour: Int, minute: Int) -> String {
        let h = hour % 24, h12 = h % 12 == 0 ? 12 : h % 12
        return (minute == 0 ? "\(h12)" : String(format: "%d:%02d", h12, minute)) + (h < 12 ? " AM" : " PM")
    }
    static func endOfDay(hour: Double, on now: Date = Date()) -> Date {
        let start = Calendar.current.startOfDay(for: now)
        return start.addingTimeInterval(hour * 3600)
    }
}

struct DriftAlert: Equatable {
    enum Kind: Equatable { case app(String), hopping }
    var kind: Kind
    var seconds = 0
    var switches = 0
    var repeatCount = 0
}

final class Drift {
    var distracting: Set<String>
    var driftAfter: Double
    var driftRepeat: Double
    var hopWindow: Double
    var hopLimit: Int
    private(set) var usage: [String: Double] = [:]
    private(set) var switches = 0
    private(set) var current: String?
    private var since = 0.0
    private var alerts = 0
    private var lastAlert = 0.0
    private var switchTimes: [Double] = []
    private var lastHop = -1e9
    private var lastTick: Double?

    init(distracting: [String], driftAfter: Double = 45, driftRepeat: Double = 90, hopWindow: Double = 120, hopLimit: Int = 10) {
        self.distracting = Set(distracting.map { $0.lowercased() })
        self.driftAfter = driftAfter; self.driftRepeat = driftRepeat
        self.hopWindow = hopWindow; self.hopLimit = hopLimit
    }

    var inDistraction: Bool { current.map(isDistracting) ?? false }

    /// An app name or a site host. "m.youtube.com" matches "youtube.com".
    func isDistracting(_ label: String) -> Bool {
        let l = label.lowercased()
        return distracting.contains(l) || distracting.contains { l.hasSuffix("." + $0) }
    }

    func reset() { usage = [:]; switches = 0; current = nil; alerts = 0; switchTimes = []; lastTick = nil; lastHop = -1e9 }

    func activated(_ app: String, at t: Double) {
        guard app != current else { return }
        if current != nil { switches += 1; switchTimes.append(t) }
        current = app; since = t; alerts = 0; lastAlert = 0
    }

    /// Call about once a second. Returns an alert when it's time for one.
    func tick(at t: Double) -> DriftAlert? {
        if let last = lastTick, let app = current { usage[app, default: 0] += min(5, t - last) }
        lastTick = t
        switchTimes.removeAll { t - $0 > hopWindow }

        if inDistraction, let app = current {
            let secs = t - since
            if secs >= driftAfter && (alerts == 0 || t - lastAlert >= driftRepeat) {
                alerts += 1; lastAlert = t
                return DriftAlert(kind: .app(app), seconds: Int(secs), repeatCount: alerts - 1)
            }
        } else if switchTimes.count >= hopLimit && t - lastHop >= hopWindow {
            lastHop = t
            let n = switchTimes.count
            switchTimes.removeAll()
            return DriftAlert(kind: .hopping, seconds: Int(hopWindow), switches: n)
        }
        return nil
    }
}

/// The words for drift, pace check-ins and celebrations. Firm, on your side.
enum PlanCopy {
    static func driftTitle(_ a: DriftAlert) -> String {
        switch a.kind {
        case .app(let name): return a.repeatCount == 0 ? "This isn't the work." : "Still in \(name)."
        case .hopping: return "You're running."
        }
    }
    static func driftBody(_ a: DriftAlert, task: String?) -> String {
        let back = task.map { "Back to: \($0)." } ?? "Close it and pick one task."
        switch a.kind {
        case .app(let name): return "\(Pace.hm(max(1, a.seconds / 60))) in \(name). \(back)"
        case .hopping: return "\(a.switches) app switches in 2 minutes. That's avoiding, not working. \(back)"
        }
    }
    static func hourTitle(_ n: Int) -> String {
        ["That's an hour.", "Two hours in.", "Three hours. Solid.", "Four hours of real work."][min(n - 1, 3)]
    }
    static func taskDone(_ t: TodoTask, next: TodoTask?, left: Int) -> (String, String) {
        let took = max(1, Int(t.spentSec / 60))
        let timing = t.spentSec < 60 ? "" : (took <= t.estimateMin ? " \(took) of \(t.estimateMin) min." : " \(took) min, guessed \(t.estimateMin).")
        let rest = left == 0 ? "That was the last one." : "\(left) left. Next: \(next?.title ?? "pick one")."
        return ("Done: \(t.title)", "\(timing.trimmingCharacters(in: .whitespaces)) \(rest)".trimmingCharacters(in: .whitespaces))
    }
}

/// Your answers to "Is this work?". Keys: "app:<name>", "site:<host>" (whole site)
/// or "site:<host>|<page title>" (one video/page). Work answers are kept for good;
/// "not work" only for the day.
struct Verdicts: Codable {
    var work: Set<String> = []
    var notWork: Set<String> = []
    var notWorkDay = ""

    func isWork(_ key: String) -> Bool {
        work.contains(key) || work.contains(Verdicts.siteKey(key))
    }
    func isNotWork(_ key: String, today: String) -> Bool {
        notWorkDay == today && (notWork.contains(key) || notWork.contains(Verdicts.siteKey(key)))
    }
    mutating func markNotWork(_ key: String, today: String) {
        if notWorkDay != today { notWork = []; notWorkDay = today }
        notWork.insert(key)
    }
    /// "site:youtube.com|Some video" -> "site:youtube.com"
    static func siteKey(_ key: String) -> String {
        key.split(separator: "|", maxSplits: 1).first.map(String.init) ?? key
    }
    /// "https://www.youtube.com/watch?v=1" -> "youtube.com"
    static func host(_ url: String) -> String? {
        guard var h = URL(string: url)?.host?.lowercased(), !h.isEmpty else { return nil }
        for p in ["www.", "m."] where h.hasPrefix(p) { h.removeFirst(p.count) }
        return h
    }
}
