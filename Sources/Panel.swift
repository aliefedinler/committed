// The Committed window. Left: the switch, what you're on now, live numbers.
// Right: today's plan, the honest pace verdict, and where the time went.
import SwiftUI

/// Everything the window shows. Updated by AppDelegate on every frame and tick.
final class Model: ObservableObject {
    @Published var running = false
    @Published var state = "Off"
    @Published var stateColor = Color.secondary
    @Published var stateSymbol = "power"
    @Published var elapsed = 0
    @Published var stats = Stats()
    @Published var phonePoses = 0
    @Published var calibrated = false
    @Published var keyboardCalibrated = false
    @Published var startAtLogin = false
    @Published var message: String?
    @Published var lastSession: String?
    // Plan
    @Published var tasks: [TodoTask] = []
    @Published var currentTaskID: UUID?
    @Published var pace = Pace(level: .empty)
    @Published var dayEndsHour: Double = 19
    @Published var dayFocused: Double = 0
    @Published var topApps: [AppTime] = []
    @Published var showGuide = false
    @Published var sessionScore = 100
    @Published var notionConnected = false
    @Published var notionStatus: String?
    @Published var showNotion = false
    @Published var paused = false
}

struct AppTime: Identifiable, Equatable {
    var name: String
    var seconds: Double
    var id: String { name }
}

struct PanelActions {
    var toggle: () -> Void
    var recalibrate: () -> Void
    var teachPhone: () -> Void
    var forgetPoses: () -> Void
    var preview: () -> Void
    var toggleLogin: () -> Void
    var openFolder: () -> Void
    var addTask: (String, Int) -> Void
    var toggleDone: (UUID) -> Void
    var setCurrent: (UUID) -> Void
    var deleteTask: (UUID) -> Void
    var setDayEnd: (Double) -> Void
    var guideSeen: () -> Void = {}
    var toggleLater: (UUID) -> Void = { _ in }
    var connectNotion: (String, String) -> Void = { _, _ in }
    var disconnectNotion: () -> Void = {}
    var syncNotion: () -> Void = {}
    var pause: (Int?) -> Void = { _ in }
    var resume: () -> Void = {}
    var moveTask: (UUID, UUID) -> Void = { _, _ in }
    var moveToSection: (UUID, Bool) -> Void = { _, _ in }
    var celebrate: () -> Void = {}
}

enum Palette {
    static let bg = Color(red: 0.055, green: 0.055, blue: 0.065)
    static let side = Color(red: 0.075, green: 0.075, blue: 0.09)
    static let card = Color.white.opacity(0.055)
    static let line = Color.white.opacity(0.07)
    static let red = Color(red: 0.95, green: 0.25, blue: 0.23)
    static let green = Color(red: 0.30, green: 0.84, blue: 0.52)
    static let amber = Color(red: 1.0, green: 0.68, blue: 0.22)
    static let blue = Color(red: 0.40, green: 0.62, blue: 1.0)
    static let purple = Color(red: 0.70, green: 0.45, blue: 1.0)

    static func pace(_ l: Pace.Level) -> Color {
        switch l {
        case .empty: blue
        case .clear, .onPace: green
        case .behind: amber
        case .wayBehind: red
        case .overtime: purple
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: Model
    let actions: PanelActions
    @State private var newTitle = ""
    @State private var newEstimate = 30
    @State private var dropTarget: UUID?

    var body: some View {
        HStack(spacing: 0) {
            left
                .frame(width: 320)
                .background(Palette.side)
            Rectangle().fill(Palette.line).frame(width: 1)
            right
        }
        .overlay { if model.showGuide { GuideView { model.showGuide = false; actions.guideSeen() } } }
        .overlay { if model.showNotion { NotionView(model: model, actions: actions) } }
        .frame(width: 880, height: 640)
        .foregroundStyle(.white)
        .background(Palette.bg)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    // MARK: Left column

    private var left: some View {
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                Text("COMMITTED").font(.system(size: 22, weight: .black)).tracking(6)
                Text("Deep work, held to account.").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .padding(.top, 34)
            Spacer(minLength: 14)
            powerButton
            statePill.padding(.top, 14)
            if model.running { pauseControl.padding(.top, 8) }
            Spacer(minLength: 16)
            nowCard
            statsGrid.padding(.top, 10)
            Spacer(minLength: 12)
            footer
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private var listProgress: Double {
        let total = model.pace.open + model.pace.doneToday
        return total == 0 ? 0 : Double(model.pace.doneToday) / Double(total)
    }

    private var powerButton: some View {
        Button(action: actions.toggle) {
            ZStack {
                Circle().fill(model.running ? Palette.red.opacity(0.13) : Color.white.opacity(0.035))
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 6).padding(3)
                Circle()
                    .trim(from: 0, to: max(0.001, listProgress))
                    .stroke(Palette.green, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
                Circle().strokeBorder(model.running ? Palette.red : Color.white.opacity(0.14), lineWidth: 2).padding(14)
                VStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(model.running ? Palette.red : .white)
                    Text(model.running ? timeString(model.elapsed) : "START")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(model.running ? .white : .secondary)
                }
            }
            .frame(width: 150, height: 150)
            .shadow(color: model.running ? Palette.red.opacity(0.4) : .clear, radius: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Start or stop a focus session (⌃⌥⌘F from anywhere). Green ring: today's list done.")
    }

    private var statePill: some View {
        HStack(spacing: 8) {
            Circle().fill(model.stateColor).frame(width: 8, height: 8)
            Text(model.running ? model.state : (model.message ?? model.lastSession ?? "Off. Camera is off."))
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    @ViewBuilder private var pauseControl: some View {
        if model.paused {
            Button(action: actions.resume) {
                Label("Resume", systemImage: "play.fill").font(.system(size: 11.5, weight: .bold))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(Palette.blue.opacity(0.25)))
                    .overlay(Capsule().strokeBorder(Palette.blue.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .help("Camera back on, counting again")
        } else {
            Menu {
                Button("5 min") { actions.pause(5) }
                Button("15 min") { actions.pause(15) }
                Button("30 min") { actions.pause(30) }
                Button("1 hour") { actions.pause(60) }
                Divider()
                Button("Until I resume") { actions.pause(nil) }
            } label: {
                Label("Pause", systemImage: "pause.fill").font(.system(size: 11.5, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .help("Step away on purpose: camera off, nothing counts for or against you")
        }
    }

    private var currentTask: TodoTask? { model.tasks.first { $0.id == model.currentTaskID } }

    private var nowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("NOW").font(.system(size: 10, weight: .heavy)).tracking(1.5).foregroundStyle(Palette.red)
                Spacer()
                if let t = currentTask {
                    Text("\(Int(t.spentSec / 60)) of \(t.estimateMin) min")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(t.overEstimate ? Palette.amber : .secondary)
                }
            }
            if let t = currentTask {
                Text(t.title).font(.system(size: 16, weight: .bold)).lineLimit(2)
                bar(t.progress, color: t.overEstimate ? Palette.amber : Palette.red, height: 5)
                Button { actions.toggleDone(t.id) } label: {
                    Label("Mark done", systemImage: "checkmark").font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            } else {
                Text(model.pace.open == 0 ? "Nothing planned. Add a task on the right." : "Pick a task on the right.")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(currentTask != nil ? Palette.red.opacity(0.35) : .clear))
    }

    private var statsGrid: some View {
        let s = model.stats
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                stat("\(model.sessionScore)%", "focused")
                stat(short(s.currentStreak), "streak")
                stat(short(model.dayFocused), "today")
            }
            GridRow {
                stat("\(s.phoneEpisodes)", "phone", warn: s.phoneEpisodes > 0)
                stat("\(s.awayEpisodes)", "looked away", warn: s.awayEpisodes > 0)
                stat("\(s.postureEpisodes)", "posture")
            }
        }
        .opacity(model.running ? 1 : 0.5)
    }

    private func stat(_ value: String, _ label: String, warn: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(warn ? Palette.red : .white)
            Text(label.uppercased()).font(.system(size: 8.5, weight: .semibold)).tracking(0.7).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11).fill(Palette.card))
    }

    private var footer: some View {
        HStack {
            Text("⌃⌥⌘F from anywhere")
            Spacer()
            Menu {
                Button("Recalibrate screens + keyboard", action: actions.recalibrate)
                Button(model.phonePoses == 0 ? "Teach a phone pose" : "Add phone pose (\(model.phonePoses) learned)", action: actions.teachPhone)
                if model.phonePoses > 0 { Button("Forget phone poses", action: actions.forgetPoses) }
                Button("Preview alerts", action: actions.preview)
                Button("Preview celebration (snow)", action: actions.celebrate)
                Divider()
                if model.notionConnected {
                    Button("Sync Notion now", action: actions.syncNotion)
                    Button("Disconnect Notion", action: actions.disconnectNotion)
                } else {
                    Button("Connect Notion…") { model.showNotion = true }
                }
                Divider()
                Button(model.startAtLogin ? "✓ Start at login" : "Start at login", action: actions.toggleLogin)
                Button("Open data folder", action: actions.openFolder)
            } label: {
                Label("Setup", systemImage: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    // MARK: Right column

    private var right: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today").font(.system(size: 26, weight: .heavy))
                    Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.notionConnected ? actions.syncNotion() : (model.showNotion = true) } label: {
                    Label(model.notionConnected ? "Notion" : "Connect Notion", systemImage: model.notionConnected ? "arrow.triangle.2.circlepath" : "link")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(model.notionStatus ?? (model.notionConnected ? "Sync from Notion" : "Pull your to-dos from Notion"))
                .padding(.trailing, 8)
                Menu {
                    ForEach([15, 16, 17, 18, 19, 20, 21, 22, 23, 24], id: \.self) { h in
                        Button(Pace.clock(hour: h, minute: 0)) { actions.setDayEnd(Double(h)) }
                    }
                } label: {
                    Label("Day ends \(Pace.clock(hour: Int(model.dayEndsHour), minute: Int(model.dayEndsHour * 60) % 60))", systemImage: "clock")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: 12, weight: .semibold))
                Button { model.showGuide = true } label: {
                    Image(systemName: "questionmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("How Committed works")
            }
            .padding(.top, 30)

            paceBanner
            taskList
            addRow
            appTime
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 18)
    }

    private var paceBanner: some View {
        let p = model.pace
        let c = Palette.pace(p.level)
        let symbol: String = switch p.level {
        case .empty: "list.bullet.clipboard"
        case .clear: "checkmark.seal.fill"
        case .onPace: "gauge.with.needle"
        case .behind: "exclamationmark.triangle.fill"
        case .wayBehind: "flame.fill"
        case .overtime: "moon.fill"
        }
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(c)
                .frame(width: 40, height: 40)
                .background(Circle().fill(c.opacity(0.16)))
            VStack(alignment: .leading, spacing: 4) {
                Text(p.headline).font(.system(size: 17, weight: .heavy))
                Text(p.detail).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if p.open > 0 {
                VStack(spacing: 0) {
                    Text("\(p.fits)/\(p.open)").font(.system(size: 22, weight: .heavy, design: .rounded)).monospacedDigit()
                    Text("FITS").font(.system(size: 8.5, weight: .bold)).tracking(1).foregroundStyle(.secondary)
                }
                .foregroundStyle(c)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(c.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(c.opacity(0.35), lineWidth: 1))
    }

    private var taskList: some View {
        let now = model.tasks.filter { !$0.done && !$0.later }
        let later = model.tasks.filter { !$0.done && $0.later }
        let done = model.tasks.filter(\.done)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if model.tasks.isEmpty {
                    Text(model.notionConnected ? "Nothing for today in Notion. Add a task below." : "Your list is empty. What has to get done today?")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                if !now.isEmpty || !later.isEmpty {
                    section("NOW", now.reduce(0) { $0 + $1.remainingMin })
                        .dropDestination(for: String.self) { ids, _ in dropOnSection(ids, later: false) }
                    if now.isEmpty {
                        Text("Nothing for this sitting. Click a task below to pull it in.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                    ForEach(now) { t in taskRow(t) }
                }
                if !later.isEmpty {
                    section("LATER TODAY", later.reduce(0) { $0 + $1.remainingMin }).padding(.top, 8)
                        .dropDestination(for: String.self) { ids, _ in dropOnSection(ids, later: true) }
                    ForEach(later) { t in taskRow(t) }
                }
                if !done.isEmpty {
                    section("DONE", nil).padding(.top, 8)
                    ForEach(done) { t in taskRow(t) }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func dropOnSection(_ ids: [String], later: Bool) -> Bool {
        guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
        actions.moveToSection(id, later); return true
    }

    private func section(_ title: String, _ minutes: Int?) -> some View {
        HStack {
            Text(title).font(.system(size: 9.5, weight: .heavy)).tracking(1.3).foregroundStyle(.secondary)
            Spacer()
            if let minutes, minutes > 0 {
                Text(Pace.hm(minutes)).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private func taskRow(_ t: TodoTask) -> some View {
        let isNow = t.id == model.currentTaskID
        return HStack(spacing: 12) {
            Button { actions.toggleDone(t.id) } label: {
                Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(t.done ? Palette.green : .white.opacity(0.45))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(t.title)
                        .font(.system(size: 13.5, weight: isNow ? .bold : .medium))
                        .strikethrough(t.done)
                        .foregroundStyle(t.done ? .secondary : .primary)
                        .lineLimit(1)
                    if isNow {
                        Text("NOW").font(.system(size: 8.5, weight: .heavy)).tracking(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.red)).foregroundStyle(.white)
                    }
                }
                if t.spentSec >= 60 && !t.done {
                    bar(t.progress, color: t.overEstimate ? Palette.amber : Palette.red.opacity(0.8), height: 3)
                }
            }
            Spacer()
            if t.notionID != nil {
                Text("N").font(.system(size: 9, weight: .black, design: .serif)).foregroundStyle(.secondary)
                    .frame(width: 16, height: 16).background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.25)))
                    .help("From Notion")
            }
            if let at = t.at, !t.done {
                Label(Pace.clock(at), systemImage: "alarm").font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.blue)
            }
            Text(t.done ? "\(max(1, Int(t.spentSec / 60)))m" : Pace.hm(t.estimateMin))
                .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.06)))
            if !t.done {
                Button { actions.toggleLater(t.id) } label: {
                    Image(systemName: t.later ? "arrow.up.circle" : "arrow.down.circle")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
                .help(t.later ? "Do it now" : "Later today")
            }
            Button { actions.deleteTask(t.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.3))
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(isNow ? Palette.red.opacity(0.10) : Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isNow ? Palette.red.opacity(0.45) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { if !t.done { actions.setCurrent(t.id) } }
        .draggable(t.id.uuidString) { dragPreview(t) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
            actions.moveTask(id, t.id); return true
        } isTargeted: { over in dropTarget = over ? t.id : (dropTarget == t.id ? nil : dropTarget) }
        .overlay(alignment: .top) {
            if dropTarget == t.id {
                Capsule().fill(Palette.blue).frame(height: 3).offset(y: -4.5)
            }
        }
        .help(t.done ? "" : "Click to work on this now. Drag to reorder.")
    }

    private func dragPreview(_ t: TodoTask) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            Text(t.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.18)))
        .foregroundStyle(.white)
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
            TextField("Add a task, press Return", text: $newTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .onSubmit(add)
            Menu {
                ForEach([10, 15, 25, 30, 45, 60, 90, 120, 180], id: \.self) { m in
                    Button(Pace.hm(m)) { newEstimate = m }
                }
            } label: { Text(Pace.hm(newEstimate)).monospacedDigit() }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("How long you think it takes")
            Button("Add", action: add)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(newTitle.trimmingCharacters(in: .whitespaces).isEmpty ? Color.white.opacity(0.08) : Palette.red))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        actions.addTask(title, newEstimate)
        newTitle = ""
    }

    private var appTime: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("WHERE TODAY WENT").font(.system(size: 9.5, weight: .heavy)).tracking(1.3).foregroundStyle(.secondary)
            if model.topApps.isEmpty {
                Text("Tracked during focus sessions only. Nothing yet.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                let maxS = model.topApps.map(\.seconds).max() ?? 1
                ForEach(model.topApps) { a in
                    HStack(spacing: 10) {
                        Text(a.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).frame(width: 130, alignment: .leading)
                        GeometryReader { g in
                            Capsule().fill(Color.white.opacity(0.06))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Palette.blue.opacity(0.75)).frame(width: max(4, g.size.width * a.seconds / maxS))
                                }
                        }
                        .frame(height: 6)
                        Text(Pace.hm(max(1, Int(a.seconds / 60)))).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func bar(_ value: Double, color: Color, height: CGFloat) -> some View {
        GeometryReader { g in
            Capsule().fill(Color.white.opacity(0.08))
                .overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(height, g.size.width * value)) }
        }
        .frame(height: height)
    }
    private func timeString(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    private func short(_ secs: Double) -> String {
        let m = Int(secs) / 60
        return m >= 60 ? "\(m / 60)h\(m % 60)" : "\(m)m"
    }
}

/// The rundown: what Committed does and how to use it. Shows on first launch
/// and from the ? button.
struct GuideView: View {
    let done: () -> Void

    private struct Item: Identifiable {
        let symbol: String, color: Color, title: String, body: String
        var id: String { title }
    }

    private let steps: [Item] = [
        Item(symbol: "list.bullet.clipboard", color: Palette.blue, title: "1. Plan the day",
             body: "Add tasks with a time guess, or pull them from Notion. NOW is this sitting, LATER TODAY waits (timed ones remind you). Click a task to work on it; drag to reorder."),
        Item(symbol: "power", color: Palette.red, title: "2. Start a session",
             body: "Big power button, the menu bar icon, or ⌃⌥⌘F from anywhere. First, look around each screen, then at your keyboard. That teaches it where \"working\" is."),
        Item(symbol: "eye", color: Palette.green, title: "3. Work. It watches.",
             body: "Typing, reading, even playing with your hair is fine. It only speaks up when you drift. Stepping away? Pause. Camera frames are never saved."),
        Item(symbol: "gauge.with.needle", color: Palette.amber, title: "4. It keeps you honest",
             body: "Focused time goes to your NOW task. The pace check says if your list still fits before day's end, at your real focus rate. Every full hour of focus brings the snow; every finished task gets a flurry."),
    ]

    private let alerts: [Item] = [
        Item(symbol: "iphone.slash", color: Palette.red, title: "Phone", body: "10s head-down with a phone. Big red card, red glow. A hand at your face doesn't count."),
        Item(symbol: "eye.trianglebadge.exclamationmark", color: Palette.amber, title: "Looking away", body: "20s off every screen. Orange card."),
        Item(symbol: "figure.run", color: Palette.purple, title: "Running away", body: "45s on a distracting app or site, or 10 app switches in 2 min. It asks \"Is this work?\" first; your answer sticks."),
        Item(symbol: "hourglass", color: Palette.blue, title: "Idle", body: "3 min with no keyboard or mouse stops counting until you confirm it's work (a tutorial, reading). Nobody at the desk = break."),
        Item(symbol: "figure.stand", color: Color.yellow, title: "Posture", body: "1 min slouching or leaning in. Small card, bottom right, at most every 5 min."),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).onTapGesture(perform: done)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("How Committed works").font(.system(size: 24, weight: .heavy))
                        Text("Plan it, start it, get caught when you run. Firm, but on your side.")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: done) {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(steps) { row($0, big: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("WHAT IT CATCHES").font(.system(size: 9.5, weight: .heavy)).tracking(1.3).foregroundStyle(.secondary)
                        ForEach(alerts) { row($0, big: false) }
                        Text("Look back at the work and the card clears itself.")
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary).padding(.top, 2)
                    }
                    .padding(16)
                    .frame(width: 290, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Palette.card))
                }
                HStack(spacing: 18) {
                    tip("gearshape", "Setup: recalibrate, teach phone poses, start at login")
                    tip("clock", "Day end: clock menu, top right")
                    tip("link", "Notion: top right")
                    Spacer()
                    Button(action: done) {
                        Text("Got it").font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 22).padding(.vertical, 9)
                            .background(Capsule().fill(Palette.red))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(28)
            .frame(width: 800)
            .background(RoundedRectangle(cornerRadius: 22).fill(Palette.side))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
        }
    }

    private func row(_ i: Item, big: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: i.symbol)
                .font(.system(size: big ? 15 : 12, weight: .bold))
                .foregroundStyle(i.color)
                .frame(width: big ? 34 : 26, height: big ? 34 : 26)
                .background(Circle().fill(i.color.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(i.title).font(.system(size: big ? 14 : 12.5, weight: .bold))
                Text(i.body).font(.system(size: big ? 12.5 : 11.5)).foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
    }
}

/// Connect a Notion to-do database: paste an integration secret and the database link.
struct NotionView: View {
    @ObservedObject var model: Model
    let actions: PanelActions
    @State private var token = ""
    @State private var link = ""

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).onTapGesture { model.showNotion = false }
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Connect Notion").font(.system(size: 22, weight: .heavy))
                    Spacer()
                    Button { model.showNotion = false } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                VStack(alignment: .leading, spacing: 9) {
                    step(1, "Open notion.so/profile/integrations → New integration (Internal). Copy its secret.")
                    step(2, "Open your to-do database in Notion → ••• (top right) → Connections → add that integration.")
                    step(3, "Copy the database link (Share → Copy link) and paste both below.")
                }
                Text("It pulls tasks dated today, overdue or undated into Later today, and ticks them off in Notion when you finish them here. Number properties named like Estimate/Minutes/Hours become time guesses; a time on the date sets a reminder.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                field("Integration secret", SecureField("ntn_… or secret_…", text: $token))
                field("Database link", TextField("https://www.notion.so/…", text: $link))
                HStack {
                    if let s = model.notionStatus {
                        Text(s).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button { actions.connectNotion(token, link) } label: {
                        Text("Connect").font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 22).padding(.vertical, 9)
                            .background(Capsule().fill(token.isEmpty || link.isEmpty ? Color.white.opacity(0.1) : Palette.red))
                    }
                    .buttonStyle(.plain)
                    .disabled(token.isEmpty || link.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
                Text("The secret is saved only in ~/.committed/notion.json on this Mac, readable by you alone.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .padding(26)
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 22).fill(Palette.side))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Palette.line))
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.system(size: 11, weight: .heavy)).frame(width: 20, height: 20).background(Circle().fill(Palette.blue.opacity(0.25)))
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field<F: View>(_ label: String, _ f: F) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label.uppercased()).font(.system(size: 9.5, weight: .heavy)).tracking(1.2).foregroundStyle(.secondary)
            f.textFieldStyle(.plain).font(.system(size: 13))
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
        }
    }
}
