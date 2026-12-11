// The decision engine: turns a stream of per-frame observations into
// "you've been on your phone for 10s" style alerts. Pure Foundation so it can be
// tested with synthetic frames, no camera needed (see tests/EngineTests.swift).
import Foundation

/// What Vision saw in one camera frame. Image coordinates are normalised 0...1,
/// origin bottom-left (Vision's convention). Angles are degrees.
struct Frame {
    var t: TimeInterval
    var face: Bool = false
    var body: Bool = false
    var yaw: Double? = nil
    var pitch: Double? = nil
    var faceCenterY: Double? = nil
    var faceHeight: Double? = nil
    /// (shoulder midpoint y - nose y) / shoulder width, nil if shoulders not visible.
    var neckRatio: Double? = nil
    /// Hands clearly visible *below your face* (where a phone is held). Hands up at
    /// your face or hair don't count: touching your face isn't holding a phone.
    var hands: Int = 0
    /// Height of the highest clearly visible hand (its centre), nil if none. Used to
    /// tell "hand in my hair / on my face" from a phone.
    var handTopY: Double? = nil
    /// Vision image-classifier confidence for "phone", 0 when not run this frame.
    var phoneConfidence: Double = 0
    /// Seconds since your last keyboard or mouse input. If you're typing, you're working.
    var inputIdle: Double = .infinity
}

/// The range of head angles you use while looking at one screen (you look
/// around a screen, especially an ultrawide, so it's a box, not a point).
struct Zone: Codable, Equatable {
    var yawLo: Double, yawHi: Double
    var pitchLo: Double, pitchHi: Double
    var faceCenterY: Double
    var faceHeight: Double

    /// How far outside the box a head angle is, in degrees (0 = inside).
    func outside(yaw: Double, pitch: Double) -> (yaw: Double, pitch: Double) {
        (max(0, yawLo - yaw, yaw - yawHi), max(0, pitchLo - pitch, pitch - pitchHi))
    }
    var center: (yaw: Double, pitch: Double) { ((yawLo + yawHi) / 2, (pitchLo + pitchHi) / 2) }
}

/// Your "sitting well" reference, captured by calibration.
struct Baseline: Codable, Equatable {
    var yaw: Double
    var pitch: Double
    var faceCenterY: Double
    var faceHeight: Double
    var neckRatio: Double?
    // Where your head goes when you glance down at the keyboard (second calibration step).
    var kbYaw: Double?
    var kbPitch: Double?
    var kbFaceCenterY: Double?
    /// Every screen you work on: [0] is the main one, then any external screens.
    var zones: [Zone]? = nil
}

/// How you sit when you're on your phone, taught once from the menu.
struct PhonePose: Codable, Equatable {
    var yaw: Double?
    var pitch: Double?
    var faceCenterY: Double?
    /// Share of teaching frames where the face was visible. Low = your face
    /// drops out of view when you look at your phone.
    var faceSeen: Double
}

struct Settings: Codable {
    var phoneAfter: Double = 10
    var awayAfter: Double = 20
    var awayYawMargin: Double = 15     // degrees past the edge of every screen = looking away
    var awayPitchMargin: Double = 20
    var postureAfter: Double = 60
    // Repeat while the condition keeps going.
    var phoneRepeat: Double = 20
    var awayRepeat: Double = 30
    var postureRepeat: Double = 300    // posture nags every 5 min at most (2 min was too naggy)
    var yawLimit: Double = 28          // degrees off your baseline = looking away
    var pitchLimit: Double = 22
    var headDownForPhone: Double = 12  // head tilt that, with a hand up, means phone
    var phoneHeadDown: Double = 13     // head tipped this far down from baseline, facing forward = phone
    var pitchDownIsPositive = true     // Vision's pitch sign on this camera (verified from real logs)
    var backAfter: Double = 4          // after an alert, need this long clean before "back on it"
    var typingGrace: Double = 3        // keyboard/mouse input this recent = working, never phone or away
    var belowKeyboardPitch: Double = 10   // head this much further down than your keyboard glance = phone
    var belowKeyboardSink: Double = 0.07  // or face this much lower than at the keyboard
    var phoneSink: Double = 0.11       // face this far below your spot, still facing forward = looking at phone
    var faceLostLowMax: Double = 180   // face vanished off the bottom: phone for up to this long, then a break
    var faceLostTurnedMax: Double = 90 // face vanished after turning aside: looking away for up to this long
    var phoneClassifierTurnedMin: Double = 0.5  // turned away from the screens, only a clear phone sighting counts
    var phoneClassifierMin: Double = 0.25
    var leanInRatio: Double = 1.25     // face 25% bigger than baseline = leaning into screen
    var sinkDrop: Double = 0.08        // face centre 8% of frame lower = slumped
    var neckCompress: Double = 0.75    // nose-to-shoulder gap shrunk to 75% = slouch
    var dropoutGrace: Double = 3       // ignore detection flicker shorter than this
    var absentAfter: Double = 6        // nobody in frame this long = you're on a break
    var handFaceGrace: Double = 3      // face hidden this soon after a hand was at it = hand in the way, still here
    // Running away on the Mac: these apps count as drift (frontmost app name, case-insensitive).
    var distractingApps: [String] = ["YouTube", "Netflix", "Prime Video", "TV", "Photos", "News", "Stocks", "Podcasts",
                                     "Books", "Discord", "Steam", "Riot Client", "League of Legends", "Instagram",
                                     "TikTok", "X", "Twitter", "Reddit", "Facebook", "Chess", "Solitaire", "Game Center"]
    var driftAfter: Double = 45        // seconds in a distracting app before the nudge
    var hopLimit = 10                  // this many app switches in 2 minutes = running
    var distractingSites: [String] = ["youtube.com", "netflix.com", "instagram.com", "tiktok.com", "x.com", "twitter.com",
                                      "reddit.com", "facebook.com", "twitch.tv", "9gag.com", "primevideo.com", "disneyplus.com"]
    var passiveAfter: Double = 180     // no keyboard/mouse this long while looking = ask "is this work?"
    var dayEndsHour: Double = 19       // the pace check plans against this time
    var paceEvery: Double = 1800       // pace check-in during a session, when behind
}

enum Condition: String, CaseIterable, Codable {
    case phone, away, posture
}

enum PostureIssue: String { case leaning, slumped }

enum CalibrationStep: String { case screen, otherScreen, keyboard, phone }

enum CalibrationResult {
    case screen(Baseline?)
    case otherScreen(Bool)
    case keyboard(Bool)
    /// A taught pose, or why it was rejected.
    case phone(PhonePose?, rejected: String?)
}

enum Status: Equatable {
    case focused, absent, calibrating
    case distracted(Condition)
}

struct Alert: Equatable {
    var condition: Condition
    var seconds: Int        // how long it has been going on
    var repeatCount: Int    // 0 = first alert of this episode
    var postureIssue: String?
}

struct Stats: Codable {
    var focused: Double = 0
    var distracted: Double = 0
    var absent: Double = 0
    var phoneEpisodes = 0
    var awayEpisodes = 0
    var postureEpisodes = 0
    var longestStreak: Double = 0
    var currentStreak: Double = 0
    var score: Int { focused + distracted < 1 ? 100 : Int((focused / (focused + distracted) * 100).rounded()) }
}

final class Engine {
    var settings: Settings
    var baseline: Baseline?
    var phonePoses: [PhonePose] = []
    private(set) var stats = Stats()
    private(set) var status: Status = .focused
    private(set) var postureIssue: PostureIssue?

    private struct Episode { var start: Double; var lastSeen: Double; var alerts = 0; var lastAlert = 0.0 }
    private var episodes: [Condition: Episode] = [:]
    private var lastPresent: Double?
    private var lastT: Double?

    // Calibration: collect frames, take medians.
    private var calibrationFrames: [Frame] = []
    private var calibrationUntil: Double?
    private var calibrating: CalibrationStep = .screen
    // Where the face was when it was last seen, to tell "looked down" from "got up".
    private var lastFace: (t: Double, y: Double, forward: Bool, down: Bool)?
    // Last time a hand was up at your face (hair, chin, rubbing eyes).
    private var lastHandAtFace: Double?

    init(settings: Settings = Settings(), baseline: Baseline? = nil) {
        self.settings = settings
        self.baseline = baseline
    }

    private var calibrationStart = 0.0

    func beginCalibration(at t: Double, seconds: Double = 5, step: CalibrationStep = .screen) {
        calibrating = step
        calibrationStart = t
        calibrationFrames = []
        calibrationUntil = t + seconds
        status = .calibrating
    }

    var isCalibrating: Bool { calibrationUntil != nil }

    /// Feed one frame. Returns alerts to deliver (usually none). `onCalibrated`
    /// reports the outcome when a calibration window closes.
    func process(_ f: Frame, onCalibrated: ((CalibrationResult) -> Void)? = nil) -> [Alert] {
        let dt = min(max(f.t - (lastT ?? f.t), 0), 2)   // cap so a stall can't dump minutes into stats
        lastT = f.t

        if let until = calibrationUntil {
            // Later steps skip the first moment while you move your head into place.
            let settling = (calibrating == .otherScreen || calibrating == .keyboard) && f.t - calibrationStart < 1.2
            if !settling && (calibrating == .phone || (f.face && f.yaw != nil)) { calibrationFrames.append(f) }
            guard f.t >= until else { return [] }
            calibrationUntil = nil
            status = .focused
            switch calibrating {
            case .screen:
                var b = Engine.baseline(from: calibrationFrames)
                if b != nil { b!.zones = Engine.zone(from: calibrationFrames).map { [$0] } }
                if let b { baseline = b }
                onCalibrated?(.screen(b))
            case .otherScreen:
                let z = Engine.zone(from: calibrationFrames)
                if let z, baseline != nil { baseline!.zones = (baseline!.zones ?? []) + [z] }
                onCalibrated?(.otherScreen(z != nil && baseline != nil))
            case .keyboard:
                let k = Engine.baseline(from: calibrationFrames)
                if let k, baseline != nil {
                    baseline!.kbYaw = k.yaw; baseline!.kbPitch = k.pitch; baseline!.kbFaceCenterY = k.faceCenterY
                }
                onCalibrated?(.keyboard(k != nil && baseline != nil))
            case .phone:
                let p = Engine.phonePose(from: calibrationFrames)
                let why = p.flatMap(rejection)
                if let p, why == nil { phonePoses.append(p) }
                onCalibrated?(.phone(why == nil ? p : nil, rejected: why))
            }
            return []
        }

        // Presence. Brief misses (blinks of the detector) don't count as leaving.
        // A face that slid off the *bottom* of the frame means you looked down
        // (phone), not that you left; standing up takes it off the top.
        // Remember which way the face was heading when it was last seen. Off the
        // bottom while facing the screens = looked down (phone). Gone after
        // turning aside = looked away. Off the top = got up (a break).
        if handAtFace(f) { lastHandAtFace = f.t }
        // A hand in front of your face (playing with your hair) hides it from the
        // camera. That's you, still here, not a phone or a walk-off.
        let occluded = !f.face && lastHandAtFace.map { f.t - $0 < settings.handFaceGrace } == true
            && lastFace.map { f.t - $0.t < 30 } == true
        if f.face, let y = f.faceCenterY {
            lastFace = (f.t, y, facingScreens(f), pitchDown(f) >= settings.phoneHeadDown)
        }
        let idle = f.inputIdle >= settings.typingGrace
        let lostLow = !f.face && !occluded && idle && lastFace.map {
            f.t - $0.t < settings.faceLostLowMax && $0.forward && ($0.y <= lowestNormalY - 0.04 || $0.down)
        } == true
        let lostTurned = !f.face && !occluded && !lostLow && lastFace.map {
            f.t - $0.t < settings.faceLostTurnedMax && !$0.forward && $0.y <= (baseline?.faceCenterY ?? 0.5) + 0.05
        } == true
        if f.face || f.body || lostLow || lostTurned || occluded { lastPresent = f.t }
        let present = lastPresent.map { f.t - $0 < settings.absentAfter } ?? false
        if !present {
            episodes.removeAll()
            postureIssue = nil
            status = .absent
            stats.absent += dt
            stats.currentStreak = 0
            return []
        }

        var seen = occluded ? [] : signals(f)
        if lostLow { seen.insert(.phone); seen.remove(.away) }
        if lostTurned && idle { seen.insert(.away); seen.remove(.phone) }
        var alerts: [Alert] = []
        for c in Condition.allCases {
            if seen.contains(c) {
                var e = episodes[c] ?? Episode(start: f.t, lastSeen: f.t)
                e.lastSeen = f.t
                let elapsed = f.t - e.start
                let first = threshold(c), again = repeatEvery(c)
                if (e.alerts == 0 && elapsed >= first) || (e.alerts > 0 && f.t - e.lastAlert >= again) {
                    alerts.append(Alert(condition: c, seconds: Int(elapsed), repeatCount: e.alerts,
                                        postureIssue: c == .posture ? postureIssue?.rawValue : nil))
                    if e.alerts == 0 { countEpisode(c) }
                    e.alerts += 1
                    e.lastAlert = f.t
                }
                episodes[c] = e
            } else if let e = episodes[c], f.t - e.lastSeen > (e.alerts > 0 ? settings.backAfter : settings.dropoutGrace) {
                episodes[c] = nil
            }
        }

        // Distracted = phone or away has crossed its threshold. Posture is a
        // nudge, not a distraction, so it never breaks your focus streak.
        let active = [Condition.phone, .away].first { c in
            guard let e = episodes[c] else { return false }
            return e.alerts > 0 || f.t - e.start >= threshold(c)
        }
        if let c = active {
            status = .distracted(c)
            stats.distracted += dt
            stats.currentStreak = 0
        } else {
            status = episodes[.posture].map { $0.alerts > 0 } == true ? .distracted(.posture) : .focused
            stats.focused += dt
            stats.currentStreak += dt
            stats.longestStreak = max(stats.longestStreak, stats.currentStreak)
        }
        return alerts
    }

    /// The lowest your face normally sits: at the keyboard if calibrated.
    private var lowestNormalY: Double {
        guard let b = baseline else { return 0.15 }
        let screens = (b.zones ?? []).map(\.faceCenterY) + [b.faceCenterY]
        return min(b.kbFaceCenterY ?? (b.faceCenterY - settings.phoneSink), screens.min()!)
    }

    /// Which conditions this single frame shows evidence of.
    func signals(_ f: Frame) -> Set<Condition> {
        var out = Set<Condition>()
        let b = baseline
        let dYaw = f.yaw.map { abs($0 - (b?.yaw ?? 0)) }
        let dPitch = f.pitch.map { abs($0 - (b?.pitch ?? 0)) }
        let sunk = f.faceCenterY.flatMap { y in b.map { $0.faceCenterY - y } } ?? 0
        // The camera rarely sees the phone itself (it's low, in your hand), so the
        // main evidence is your head: dropped well below your spot while still
        // facing your screens, or matching the phone pose you taught it.
        // Turned aside or looking up is never "phone"; that's looking away.
        let facingForward = facingScreens(f)
        let tipDown = pitchDown(f)
        let headDown = facingForward && (tipDown >= settings.headDownForPhone || sunk >= settings.sinkDrop * 1.5)
        // Looking at the keyboard tips your head down too, so once the keyboard
        // glance is calibrated, only "further down than the keyboard" counts.
        var headLow = false
        if let b, f.face, facingForward {
            if let kbPitch = b.kbPitch, let kbY = b.kbFaceCenterY {
                let belowKb = f.pitch.map { ($0 - kbPitch) * (settings.pitchDownIsPositive ? 1 : -1) } ?? 0
                let sunkKb = f.faceCenterY.map { kbY - $0 } ?? 0
                headLow = belowKb >= settings.belowKeyboardPitch || sunkKb >= settings.belowKeyboardSink
            } else {
                headLow = tipDown >= settings.phoneHeadDown || sunk >= settings.phoneSink
            }
        }
        // Typing or using the mouse means you're working, whatever your head is doing.
        let working = f.inputIdle < settings.typingGrace
        // A hand up at your face throws off the head angles (and your head tilts into
        // it). Only a clear sighting of the phone itself counts then.
        let touchingFace = handAtFace(f)
        let phone = !working && (
            f.phoneConfidence >= (facingForward ? settings.phoneClassifierMin : settings.phoneClassifierTurnedMin)
            || (!touchingFace && f.hands > 0 && f.face && headDown)
            || (!touchingFace && headLow)
            || (!touchingFace && matchesPhonePose(f)))
        if phone { out.insert(.phone) }

        if !phone, !working {
            var turned = (dYaw ?? 0) >= settings.yawLimit || (dPitch ?? 0) >= settings.pitchLimit + 8
            if let zones = b?.zones, !zones.isEmpty, let yaw = f.yaw, let pitch = f.pitch {
                // Away only when you're outside every screen (and not at the keyboard).
                let onAScreen = zones.contains { z in
                    let o = z.outside(yaw: yaw, pitch: pitch)
                    return o.yaw < settings.awayYawMargin && o.pitch < settings.awayPitchMargin
                }
                turned = !onAScreen && !atKeyboardGlance(f)
            }
            if turned || (!f.face && f.body) { out.insert(.away) }
        }

        postureIssue = nil
        // A keyboard glance lowers your face too; don't call that slouching.
        let atKeyboard = atKeyboardGlance(f)
        // Compare posture against the screen you're looking at right now: your face
        // sits differently in the frame when you turn to the external screen.
        let ref = nearestZone(f)
        let refY = ref?.faceCenterY ?? b?.faceCenterY
        let refH = ref?.faceHeight ?? b?.faceHeight
        let sunkHere = f.faceCenterY.flatMap { y in refY.map { $0 - y } } ?? 0
        if !phone, !out.contains(.away), f.face, let b, let refH {
            if let h = f.faceHeight, h >= refH * settings.leanInRatio {
                postureIssue = .leaning
            } else if !atKeyboard && sunkHere >= settings.sinkDrop && sunkHere < settings.phoneSink {
                postureIssue = .slumped
            } else if let r = f.neckRatio, let br = b.neckRatio, r <= br * settings.neckCompress {
                postureIssue = .slumped
            }
            if postureIssue != nil { out.insert(.posture) }
        }
        return out
    }

    /// Head pointed at one of your screens horizontally (or roughly ahead if
    /// screens aren't calibrated). Ignores pitch: looking down is still "facing".
    func facingScreens(_ f: Frame) -> Bool {
        guard let yaw = f.yaw else { return false }
        if let zones = baseline?.zones, !zones.isEmpty {
            return zones.contains { max(0, $0.yawLo - yaw, yaw - $0.yawHi) < settings.awayYawMargin }
        }
        return abs(yaw - (baseline?.yaw ?? 0)) < settings.yawLimit
    }

    /// Degrees your head is tipped down past the bottom edge of your lowest screen
    /// (negative = still on a screen or looking up). Measured from the edge, not the
    /// centre: reading the bottom of the screen is not looking down at a phone.
    private func pitchDown(_ f: Frame) -> Double {
        f.pitch.map { ($0 - screenFloorPitch) * (settings.pitchDownIsPositive ? 1 : -1) } ?? 0
    }

    private var screenFloorPitch: Double {
        guard let b = baseline else { return 0 }
        guard let zones = b.zones, !zones.isEmpty else { return b.pitch }
        return settings.pitchDownIsPositive ? zones.map(\.pitchHi).max()! : zones.map(\.pitchLo).min()!
    }

    /// A hand is up at your face: level with your eyes or higher (hair, rubbing eyes,
    /// chin on hand). A phone is held below the face.
    func handAtFace(_ f: Frame) -> Bool {
        guard let top = f.handTopY else { return false }
        if f.face, let y = f.faceCenterY {
            return top >= y - (f.faceHeight ?? 0.25) * 0.3
        }
        // Face hidden: a hand where the face last was is covering it.
        return lastFace.map { top >= $0.y - 0.2 } ?? false
    }

    private func atKeyboardGlance(_ f: Frame) -> Bool {
        guard let b = baseline, let kp = b.kbPitch, let p = f.pitch else { return false }
        let screenPitch = nearestZone(f)?.center.pitch ?? b.pitch
        return abs(p - kp) < abs(p - screenPitch)
    }

    /// The screen zone your head is pointed at (or closest to).
    func nearestZone(_ f: Frame) -> Zone? {
        guard let zones = baseline?.zones, !zones.isEmpty, let yaw = f.yaw, let pitch = f.pitch else { return nil }
        return zones.min { a, b in
            let oa = a.outside(yaw: yaw, pitch: pitch), ob = b.outside(yaw: yaw, pitch: pitch)
            return oa.yaw + oa.pitch < ob.yaw + ob.pitch
        }
    }

    /// True when this frame looks more like one of your taught phone poses than
    /// like your screen or keyboard pose.
    func matchesPhonePose(_ f: Frame) -> Bool {
        guard f.face, let yaw = f.yaw, let pitch = f.pitch, let y = f.faceCenterY else { return false }
        let here = (yaw, pitch, y)
        let normal = ([screenRef, keyboardRef] + zoneRefs).compactMap { Engine.dist(here, $0) }.min() ?? .infinity
        return phonePoses.contains { p in
            guard let d = Engine.dist(here, (p.yaw, p.pitch, p.faceCenterY)) else { return false }
            return d < 2.2 && d < normal * 0.8
        }
    }

    /// Why a freshly taught phone pose would be useless (it's really your screen or keyboard pose).
    func rejection(_ p: PhonePose) -> String? {
        guard let yaw = p.yaw, let pitch = p.pitch, let y = p.faceCenterY else { return nil }
        if let d = Engine.dist((yaw, pitch, y), screenRef), d < 1.3 { return "That's how you look at your screen." }
        for z in baseline?.zones ?? [] {
            let o = z.outside(yaw: yaw, pitch: pitch)
            if o.yaw < 5 && o.pitch < 5 { return "That's how you look at one of your screens." }
        }
        if let d = Engine.dist((yaw, pitch, y), keyboardRef), d < 1.3 { return "That's how you look at your keyboard." }
        return nil
    }

    private var screenRef: (Double?, Double?, Double?) { (baseline?.yaw, baseline?.pitch, baseline?.faceCenterY) }
    private var keyboardRef: (Double?, Double?, Double?) { (baseline?.kbYaw, baseline?.kbPitch, baseline?.kbFaceCenterY) }
    private var zoneRefs: [(Double?, Double?, Double?)] {
        (baseline?.zones ?? []).map { ($0.center.yaw, $0.center.pitch, $0.faceCenterY) }
    }

    static func dist(_ a: (Double, Double, Double), _ b: (Double?, Double?, Double?)) -> Double? {
        guard let yaw = b.0, let pitch = b.1, let y = b.2 else { return nil }
        return abs(a.0 - yaw) / 15 + abs(a.1 - pitch) / 10 + abs(a.2 - y) / 0.06
    }

    func threshold(_ c: Condition) -> Double {
        switch c { case .phone: settings.phoneAfter; case .away: settings.awayAfter; case .posture: settings.postureAfter }
    }
    func repeatEvery(_ c: Condition) -> Double {
        switch c { case .phone: settings.phoneRepeat; case .away: settings.awayRepeat; case .posture: settings.postureRepeat }
    }
    private func countEpisode(_ c: Condition) {
        switch c { case .phone: stats.phoneEpisodes += 1; case .away: stats.awayEpisodes += 1; case .posture: stats.postureEpisodes += 1 }
    }

    func resetSession() {
        stats = Stats(); clearMoment()
    }

    /// Forget what's happening right now but keep the session's totals (after a pause).
    func clearMoment() {
        episodes = [:]; lastPresent = nil; lastT = nil; status = .focused; postureIssue = nil; lastFace = nil; lastHandAtFace = nil
    }

    static func phonePose(from all: [Frame]) -> PhonePose? {
        guard let t0 = all.first?.t else { return nil }
        let frames = all.filter { $0.t - t0 >= 1.5 }   // skip the moment of picking it up
        guard frames.count >= 8 else { return nil }
        let faces = frames.filter { $0.face }
        func med(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.sorted()[xs.count / 2] }
        return PhonePose(yaw: med(faces.compactMap(\.yaw)), pitch: med(faces.compactMap(\.pitch)),
                         faceCenterY: med(faces.compactMap(\.faceCenterY)),
                         faceSeen: Double(faces.count) / Double(frames.count))
    }

    /// A screen zone from frames of you looking around that screen: the middle
    /// 70% of yaw and pitch (drops stray glances), at least ±4° and at most
    /// ±24° yaw / ±14° pitch wide, so an over-enthusiastic sweep can't swallow
    /// "looking away".
    static func zone(from frames: [Frame]) -> Zone? {
        let yaws = frames.compactMap(\.yaw).sorted(), pitches = frames.compactMap(\.pitch).sorted()
        let ys = frames.compactMap(\.faceCenterY).sorted(), hs = frames.compactMap(\.faceHeight).sorted()
        guard yaws.count >= 5, pitches.count >= 5, !ys.isEmpty, !hs.isEmpty else { return nil }
        func pct(_ xs: [Double], _ q: Double) -> Double { xs[min(xs.count - 1, Int(Double(xs.count - 1) * q + 0.5))] }
        func clamp(_ lo: Double, _ hi: Double, max cap: Double) -> (Double, Double) {
            let mid = (lo + hi) / 2, half = min(max((hi - lo) / 2, 4), cap); return (mid - half, mid + half)
        }
        let (yl, yh) = clamp(pct(yaws, 0.15), pct(yaws, 0.85), max: 24)
        let (pl, ph) = clamp(pct(pitches, 0.15), pct(pitches, 0.85), max: 14)
        return Zone(yawLo: yl, yawHi: yh, pitchLo: pl, pitchHi: ph, faceCenterY: ys[ys.count / 2], faceHeight: hs[hs.count / 2])
    }

    static func baseline(from frames: [Frame]) -> Baseline? {
        guard frames.count >= 5 else { return nil }
        func med(_ xs: [Double]) -> Double? {
            guard !xs.isEmpty else { return nil }
            let s = xs.sorted(); return s[s.count / 2]
        }
        guard let yaw = med(frames.compactMap(\.yaw)), let pitch = med(frames.compactMap(\.pitch)),
              let y = med(frames.compactMap(\.faceCenterY)), let h = med(frames.compactMap(\.faceHeight))
        else { return nil }
        let necks = frames.compactMap(\.neckRatio)
        return Baseline(yaw: yaw, pitch: pitch, faceCenterY: y, faceHeight: h,
                        neckRatio: necks.count >= frames.count / 2 ? med(necks) : nil)
    }
}

/// Firm-coach copy. Short, direct, no lectures.
enum Copy {
    static func title(_ a: Alert) -> String {
        switch a.condition {
        case .phone: return ["Phone down.", "Still on the phone.", "Phone. Down. Now."][min(a.repeatCount, 2)]
        case .away: return ["Eyes back on the work.", "Still looking away.", "Back to it."][min(a.repeatCount, 2)]
        case .posture: return "Posture check"
        }
    }
    static func body(_ a: Alert) -> String {
        let t = Copy.duration(a.seconds)
        switch a.condition {
        case .phone: return "\(t) on your phone. Put it face down and get back in."
        case .away: return "You've been looking away for \(t). Refocus."
        case .posture:
            return a.postureIssue == PostureIssue.leaning.rawValue
                ? "You're leaning into the screen. Sit back, shoulders down."
                : "You're slouching. Sit up tall, shoulders back."
        }
    }
    static func duration(_ s: Int) -> String {
        s < 60 ? "\(s)s" : (s % 60 == 0 ? "\(s / 60) min" : "\(s / 60)m \(s % 60)s")
    }
}
