// Reads the frontmost browser tab's address and title through AppleScript, so a
// work video can be told from a distraction. macOS asks once per browser
// ("Committed wants to control Google Chrome"); say no and it falls back to the
// app name only. Only runs during focus sessions.
import Foundation

enum Browser {
    private static let chromium = ["Google Chrome", "Brave Browser", "Microsoft Edge", "Arc", "Vivaldi", "Opera", "Chromium"]

    static func isBrowser(_ app: String) -> Bool { chromium.contains(app) || app == "Safari" }

    private static let queue = DispatchQueue(label: "committed.browser")
    private static var busy = false

    /// Reads the active tab off the main thread, then calls back on main with (url, title).
    static func activeTab(_ app: String, done: @escaping (String, String) -> Void) {
        guard isBrowser(app), !busy else { return }
        busy = true
        let source: String
        if app == "Safari" {
            source = """
            tell application "Safari"
              if (count of documents) is 0 then return ""
              return (URL of front document) & linefeed & (name of front document)
            end tell
            """
        } else {
            source = """
            tell application "\(app)"
              if (count of windows) is 0 then return ""
              set t to active tab of front window
              return (URL of t) & linefeed & (title of t)
            end tell
            """
        }
        queue.async {
            var err: NSDictionary?
            let out = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue ?? ""
            let parts = out.split(separator: "\n", maxSplits: 1).map(String.init)
            DispatchQueue.main.async {
                busy = false
                guard parts.count == 2 else { return }
                done(parts[0], parts[1])
            }
        }
    }
}
