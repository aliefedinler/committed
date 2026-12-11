// Pulls today's to-dos from a Notion database and ticks them off there when you
// finish them here. Uses a Notion internal integration token that you paste
// into the app (stored in ~/.committed/notion.json, readable only by you).
//
// Works with any to-do database: it reads the schema and finds
//   title     the title property
//   done      a checkbox (prefers one named Done/Complete), or a Status /
//             Select property whose "done" option it detects
//   estimate  a number property named like Estimate / Minutes / Time / Hours
//   date      a date property (prefers Do/When/Date/Due/Scheduled)
// Tasks dated after today are skipped; tasks with a time today become
// "Later today" with a reminder at that time.
import Foundation

struct NotionConfig: Codable {
    var token: String
    var database: String
}

struct NotionSchema: Equatable {
    var title: String
    var checkbox: String?
    var status: String?          // a status or select property
    var statusIsSelect = false
    var doneOptions: [String] = []   // option names that mean done; first one is used when ticking off
    var estimate: String?
    var estimateHours = false
    var date: String?
}

struct NotionItem: Equatable {
    var id: String
    var title: String
    var done: Bool
    var minutes: Int?
    var date: String?
}

enum NotionError: LocalizedError {
    case badLink, http(Int, String), noTitle
    var errorDescription: String? {
        switch self {
        case .badLink: return "That doesn't look like a Notion database link."
        case .http(401, _): return "Notion rejected the token. Copy the integration secret again."
        case .http(404, _): return "Can't see that database. In Notion: ••• → Connections → add your integration."
        case .http(let c, let m): return "Notion error \(c): \(m)"
        case .noTitle: return "That database has no title property."
        }
    }
}

enum Notion {
    // MARK: Parsing (pure)

    /// The 32-hex database id from a link, or the id itself.
    static func databaseID(from link: String) -> String? {
        let path = link.split(separator: "?").first.map(String.init) ?? link
        let hex = path.replacingOccurrences(of: "-", with: "")
        guard let r = hex.range(of: "[0-9a-fA-F]{32}", options: [.regularExpression, .backwards]) else { return nil }
        return String(hex[r]).lowercased()
    }

    private static func matches(_ name: String, _ pattern: String) -> Bool {
        name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func schema(from db: [String: Any]) -> NotionSchema? {
        guard let props = db["properties"] as? [String: [String: Any]] else { return nil }
        func named(_ type: String) -> [String] { props.filter { $0.value["type"] as? String == type }.map(\.key).sorted() }
        guard let title = named("title").first else { return nil }
        var s = NotionSchema(title: title)

        let boxes = named("checkbox")
        s.checkbox = boxes.first { matches($0, "done|complete|finished|✓|✅") } ?? boxes.first

        if s.checkbox == nil {
            let doneWord = "^(done|complete|completed|finished|closed)$"
            if let st = named("status").first, let cfg = props[st]?["status"] as? [String: Any] {
                let options = (cfg["options"] as? [[String: Any]]) ?? []
                let groups = (cfg["groups"] as? [[String: Any]]) ?? []
                let completeIDs = Set(groups.filter { ($0["name"] as? String)?.lowercased() == "complete" }
                    .flatMap { ($0["option_ids"] as? [String]) ?? [] })
                var done = options.filter { completeIDs.contains($0["id"] as? String ?? "") }.compactMap { $0["name"] as? String }
                if done.isEmpty { done = options.compactMap { $0["name"] as? String }.filter { matches($0, doneWord) } }
                s.status = st; s.doneOptions = done
            } else if let sel = named("select").first(where: { matches($0, "status|state|stage|progress") }),
                      let cfg = props[sel]?["select"] as? [String: Any] {
                let names = ((cfg["options"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
                s.status = sel; s.statusIsSelect = true
                s.doneOptions = names.filter { matches($0, doneWord) }
            }
        }

        let numbers = named("number")
        if let est = numbers.first(where: { matches($0, "estimate|minute|mins|time|duration|hour|hrs|length") }) {
            s.estimate = est
            s.estimateHours = matches(est, "hour|hrs") && !matches(est, "min")
        }
        let dates = named("date")
        s.date = dates.first { matches($0, "^do\\b|when|^date|due|schedul|plan|today") } ?? dates.first
        return s
    }

    static func items(from pages: [[String: Any]], schema s: NotionSchema) -> [NotionItem] {
        pages.compactMap { page in
            guard let id = page["id"] as? String,
                  page["archived"] as? Bool != true, page["in_trash"] as? Bool != true,
                  let props = page["properties"] as? [String: [String: Any]] else { return nil }
            let title = ((props[s.title]?["title"] as? [[String: Any]]) ?? [])
                .compactMap { $0["plain_text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            var done = false
            if let cb = s.checkbox { done = props[cb]?["checkbox"] as? Bool ?? false }
            else if let st = s.status {
                let v = props[st]?[s.statusIsSelect ? "select" : "status"] as? [String: Any]
                done = (v?["name"] as? String).map { s.doneOptions.contains($0) } ?? false
            }
            var minutes: Int?
            if let e = s.estimate, let n = props[e]?["number"] as? Double, n > 0 {
                minutes = Int((s.estimateHours ? n * 60 : n).rounded())
            }
            let date = s.date.flatMap { (props[$0]?["date"] as? [String: Any])?["start"] as? String }
            return NotionItem(id: id, title: title, done: done, minutes: minutes, date: date)
        }
    }

    /// Whether a task belongs on today's list, and at what time if it has one.
    static func plan(_ item: NotionItem, now: Date = Date()) -> (include: Bool, at: Date?) {
        guard let raw = item.date else { return (true, nil) }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        if raw.count == 10 {   // date only, "2026-12-08", in your time zone
            let f = DateFormatter(); f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
            guard let d = f.date(from: raw) else { return (true, nil) }
            return (d <= today, nil)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) else { return (true, nil) }
        if cal.startOfDay(for: d) > today { return (false, nil) }
        return (true, cal.isDate(d, inSameDayAs: now) ? d : nil)
    }

    // MARK: Network

    private static func call(_ path: String, method: String = "GET", body: [String: Any]? = nil, token: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://api.notion.com/v1/" + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw NotionError.http(code, json["message"] as? String ?? "") }
        return json
    }

    static func fetch(_ cfg: NotionConfig) async throws -> (NotionSchema, [NotionItem]) {
        let db = try await call("databases/\(cfg.database)", token: cfg.token)
        guard let schema = schema(from: db) else { throw NotionError.noTitle }
        var pages: [[String: Any]] = []
        var cursor: String?
        repeat {
            var body: [String: Any] = ["page_size": 100]
            if let cursor { body["start_cursor"] = cursor }
            let r = try await call("databases/\(cfg.database)/query", method: "POST", body: body, token: cfg.token)
            pages += (r["results"] as? [[String: Any]]) ?? []
            cursor = (r["has_more"] as? Bool == true) ? r["next_cursor"] as? String : nil
        } while cursor != nil && pages.count < 1000
        return (schema, items(from: pages, schema: schema))
    }

    /// Ticks the page off (or back on) in Notion. Status properties are only set to
    /// done; un-ticking leaves Notion's status alone.
    static func setDone(_ pageID: String, done: Bool, schema s: NotionSchema, cfg: NotionConfig) async throws {
        var props: [String: Any] = [:]
        if let cb = s.checkbox { props[cb] = ["checkbox": done] }
        else if let st = s.status, done, let option = s.doneOptions.first {
            props[st] = [s.statusIsSelect ? "select" : "status": ["name": option]]
        }
        guard !props.isEmpty else { return }
        _ = try await call("pages/\(pageID)", method: "PATCH", body: ["properties": props], token: cfg.token)
    }
}
