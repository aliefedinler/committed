// Tests for Pace (to-do list vs. the clock) and Drift (running away to other apps).
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(msg)") }
}

let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(14 * 3600)   // 14:00
func task(_ title: String, _ est: Int, spent: Double = 0, done: Bool = false) -> TodoTask {
    TodoTask(title: title, estimateMin: est, spentSec: spent, done: done, doneAt: done ? now : nil)
}

// 1. Empty list asks for a plan.
do {
    let p = Pace.compute(tasks: [], now: now, end: now.addingTimeInterval(4 * 3600), focusRatio: 0.8)
    check(p.level == .empty && p.headline == "No plan yet.", "\(p)")
}

// 2. Everything fits: on pace.
do {
    let p = Pace.compute(tasks: [task("a", 60), task("b", 30)], now: now, end: now.addingTimeInterval(3 * 3600), focusRatio: 0.9)
    check(p.level == .onPace && p.fits == 2 && p.open == 2, "\(p)")
    check(p.capacityMin == 162, "capacity \(p.capacityMin)")
}

// 3. Seven tasks, four hours at 60% focus: honest "3 of 7".
do {
    let ts = [task("a", 45), task("b", 45), task("c", 45), task("d", 60), task("e", 60), task("f", 30), task("g", 90)]
    let p = Pace.compute(tasks: ts, now: now, end: now.addingTimeInterval(4 * 3600), focusRatio: 0.6)
    check(p.capacityMin == 144, "capacity \(p.capacityMin)")
    check(p.fits == 3 && p.headline == "At this pace you finish 3 of 7.", "\(p.headline)")
    check(p.level == .wayBehind, "level \(p.level)")
    check(p.detail.contains("60% focus") && p.detail.contains("Pick"), p.detail)
}

// 4. Better focus changes the verdict.
do {
    let ts = [task("a", 60), task("b", 60), task("c", 60)]
    let low = Pace.compute(tasks: ts, now: now, end: now.addingTimeInterval(3 * 3600), focusRatio: 0.5)
    let high = Pace.compute(tasks: ts, now: now, end: now.addingTimeInterval(3 * 3600), focusRatio: 1.0)
    check(low.fits == 1 && low.level == .wayBehind, "low \(low.fits)")
    check(high.fits == 3 && high.level == .onPace, "high \(high.fits)")
}

// 5. Time already spent counts; over-estimate tasks still need 5 min.
do {
    check(task("a", 60, spent: 40 * 60).remainingMin == 20, "spent")
    check(task("a", 30, spent: 50 * 60).remainingMin == 5, "over")
    check(task("a", 30, spent: 50 * 60).overEstimate, "overEstimate")
    check(task("a", 30, done: true).remainingMin == 0, "done")
}

// 6. Past the end time: overtime. All done: cleared.
do {
    let p = Pace.compute(tasks: [task("a", 30)], now: now, end: now.addingTimeInterval(-60), focusRatio: 0.8)
    check(p.level == .overtime, "\(p.level)")
    let c = Pace.compute(tasks: [task("a", 30, done: true)], now: now, end: now.addingTimeInterval(3600), focusRatio: 0.8)
    check(c.level == .clear && c.doneToday == 1, "\(c)")
}

// 7. Focus rate defaults to 75% until 10 minutes are observed.
do {
    var d = DayLog(day: "x"); d.focused = 100; d.distracted = 100
    check(d.focusRatio == 0.75, "default \(d.focusRatio)")
    d.focused = 900; d.distracted = 300
    check(abs(d.focusRatio - 0.75) < 0.001 && DayLog(day: "y", focused: 1200, distracted: 0).focusRatio == 1, "ratio")
}

// 8. Drift: a distracting app alerts at 45s, repeats every 90s, resets on leaving.
do {
    let d = Drift(distracting: ["YouTube", "Discord"])
    d.activated("Xcode", at: 0)
    var alerts: [(Double, DriftAlert)] = []
    for t in stride(from: 0.0, through: 300, by: 1) {
        if t == 100 { d.activated("Discord", at: t) }
        if let a = d.tick(at: t) { alerts.append((t, a)) }
    }
    check(alerts.map { $0.0 } == [145, 235], "times \(alerts.map { $0.0 })")
    check(alerts.first?.1.kind == .app("Discord") && alerts.last?.1.repeatCount == 1, "\(alerts)")
    check(abs((d.usage["Xcode"] ?? 0) - 100) < 1.1 && abs((d.usage["Discord"] ?? 0) - 200) < 1.1, "usage \(d.usage)")
    d.activated("Xcode", at: 301)
    check(d.tick(at: 302) == nil && !d.inDistraction, "left the app")
}

// 9. Work apps never alert, however long.
do {
    let d = Drift(distracting: ["YouTube"])
    d.activated("Ableton Live 12 Suite", at: 0)
    var n = 0
    for t in stride(from: 0.0, through: 3600, by: 1) { if d.tick(at: t) != nil { n += 1 } }
    check(n == 0, "work app alerted \(n)")
}

// 10. Hopping: 10 switches inside 2 minutes = running; slow switching is fine.
do {
    let d = Drift(distracting: [])
    var hop: DriftAlert?
    for i in 0...10 {
        let t = Double(i) * 8
        d.activated(i % 2 == 0 ? "Mail" : "Safari", at: t)
        if let a = d.tick(at: t) { hop = a }
    }
    check(hop?.kind == .hopping && (hop?.switches ?? 0) == 10, "hop \(String(describing: hop))")
    let slow = Drift(distracting: [])
    var n = 0
    for i in 0...30 {
        let t = Double(i) * 30
        slow.activated(i % 2 == 0 ? "Mail" : "Safari", at: t)
        if slow.tick(at: t) != nil { n += 1 }
    }
    check(n == 0, "slow switching alerted \(n)")
}

// 11. Copy: honest, names the task.
do {
    let a = DriftAlert(kind: .app("YouTube"), seconds: 120)
    check(PlanCopy.driftBody(a, task: "Write proposal") == "2 min in YouTube. Back to: Write proposal.", PlanCopy.driftBody(a, task: "Write proposal"))
    let (t, b) = PlanCopy.taskDone(task("Mix intro", 60, spent: 45 * 60), next: task("Emails", 20), left: 2)
    check(t == "Done: Mix intro" && b == "45 of 60 min. 2 left. Next: Emails.", b)
}

// 12. Clock is 12-hour US style.
do {
    check(Pace.clock(hour: 19, minute: 0) == "7 PM" && Pace.clock(hour: 18, minute: 30) == "6:30 PM", "pm")
    check(Pace.clock(hour: 0, minute: 0) == "12 AM" && Pace.clock(hour: 12, minute: 5) == "12:05 PM" && Pace.clock(hour: 24, minute: 0) == "12 AM", "edges")
}

// 13. Sites match by suffix; verdicts by page or whole site.
do {
    let d = Drift(distracting: ["youtube.com", "Discord"])
    check(d.isDistracting("m.youtube.com") && d.isDistracting("youtube.com") && d.isDistracting("discord"), "suffix")
    check(!d.isDistracting("notyoutube.com") && !d.isDistracting("github.com"), "no false match")
    check(Verdicts.host("https://www.youtube.com/watch?v=1") == "youtube.com" && Verdicts.host("nope") == nil, "host")
    var v = Verdicts()
    v.work.insert("site:youtube.com|Mixing bass in Ableton")
    check(v.isWork("site:youtube.com|Mixing bass in Ableton") && !v.isWork("site:youtube.com|Cat videos"), "page verdict")
    v.work.insert("site:docs.google.com")
    check(v.isWork("site:docs.google.com|Proposal draft"), "site verdict")
    v.markNotWork("site:youtube.com|Cat videos", today: "d1")
    check(v.isNotWork("site:youtube.com|Cat videos", today: "d1") && !v.isNotWork("site:youtube.com|Cat videos", today: "d2"), "not-work is per day")
}

// 14. Old tasks.json (no later/at/notionID) still loads.
do {
    let old = #"[{"id":"9F1B5C1E-6A3B-4C8D-9E2F-1A2B3C4D5E6F","title":"Old","estimateMin":45,"spentSec":0,"done":false,"created":0}]"#
    let t = try? JSONDecoder().decode([TodoTask].self, from: Data(old.utf8))
    check(t?.first?.title == "Old" && t?.first?.later == false && t?.first?.notionID == nil, "old decode \(String(describing: t))")
    let day = try? JSONDecoder().decode(DayLog.self, from: Data(#"{"day":"x","focused":5,"distracted":1,"apps":{},"switches":0,"celebrated":0}"#.utf8))
    check(day?.idle == 0 && day?.focused == 5, "old daylog")
}

// 15. Notion: link parsing, schema detection, items, date planning.
do {
    check(Notion.databaseID(from: "https://www.notion.so/myspace/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d?v=ffffffffffffffffffffffffffffffff") == "1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d", "link")
    check(Notion.databaseID(from: "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d") == "1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d", "dashed id")
    check(Notion.databaseID(from: "https://notion.so/nothing") == nil, "bad link")

    let db: [String: Any] = ["properties": [
        "Name": ["type": "title"],
        "Status": ["type": "status", "status": [
            "options": [["id": "a", "name": "Not started"], ["id": "b", "name": "In progress"], ["id": "c", "name": "Done"]],
            "groups": [["name": "To-do", "option_ids": ["a"]], ["name": "In progress", "option_ids": ["b"]], ["name": "Complete", "option_ids": ["c"]]]]],
        "Estimate (min)": ["type": "number"],
        "Do date": ["type": "date"],
        "Created": ["type": "created_time"],
    ]]
    let s = Notion.schema(from: db)
    check(s?.title == "Name" && s?.status == "Status" && s?.doneOptions == ["Done"] && s?.estimate == "Estimate (min)" && s?.date == "Do date" && s?.checkbox == nil, "schema \(String(describing: s))")

    let hoursDB: [String: Any] = ["properties": ["Task": ["type": "title"], "Done": ["type": "checkbox"], "Hours": ["type": "number"]]]
    let hs = Notion.schema(from: hoursDB)
    check(hs?.checkbox == "Done" && hs?.estimateHours == true, "hours schema")

    func page(_ id: String, _ title: String, status: String, est: Double?, date: String?) -> [String: Any] {
        var p: [String: Any] = ["Name": ["title": [["plain_text": title]]], "Status": ["status": ["name": status]]]
        p["Estimate (min)"] = ["number": est as Any]
        p["Do date"] = ["date": date.map { ["start": $0] } as Any]
        return ["id": id, "properties": p]
    }
    let items = Notion.items(from: [page("1", "Write proposal", status: "In progress", est: 45, date: nil),
                                    page("2", "Old thing", status: "Done", est: nil, date: nil),
                                    page("3", "", status: "Not started", est: 10, date: nil)], schema: s!)
    check(items.count == 2 && items[0].minutes == 45 && !items[0].done && items[1].done && items[1].minutes == nil, "items \(items)")
    let hi = Notion.items(from: [["id": "h", "properties": ["Task": ["title": [["plain_text": "Mix"]]], "Done": ["checkbox": false], "Hours": ["number": 1.5]]]], schema: hs!)
    check(hi.first?.minutes == 90, "hours to minutes")

    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    let todayS = f.string(from: now), tomorrowS = f.string(from: now.addingTimeInterval(86400)), yesterdayS = f.string(from: now.addingTimeInterval(-86400))
    check(Notion.plan(NotionItem(id: "", title: "", done: false, date: todayS), now: now) == (true, nil), "today")
    check(Notion.plan(NotionItem(id: "", title: "", done: false, date: yesterdayS), now: now).include, "overdue")
    check(!Notion.plan(NotionItem(id: "", title: "", done: false, date: tomorrowS), now: now).include, "tomorrow skipped")
    let iso = ISO8601DateFormatter(); iso.timeZone = .current
    let at4 = Calendar.current.startOfDay(for: now).addingTimeInterval(16 * 3600)
    let r = Notion.plan(NotionItem(id: "", title: "", done: false, date: iso.string(from: at4)), now: now)
    check(r.include && r.at == at4, "timed today \(r)")
}

print(failures == 0 ? "plan: all passed" : "plan: \(failures) failed")
exit(failures == 0 ? 0 : 1)
