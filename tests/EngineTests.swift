// Synthetic-frame tests for Engine. Frames at 4 fps, like the real camera.
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(msg)") }
}

let base = Baseline(yaw: 0, pitch: 0, faceCenterY: 0.55, faceHeight: 0.30, neckRatio: 0.9)
func good(_ t: Double) -> Frame {
    Frame(t: t, face: true, body: true, yaw: 2, pitch: -1, faceCenterY: 0.55, faceHeight: 0.30, neckRatio: 0.9)
}
/// Runs `seconds` of frames from `make`, returning (time, alert) pairs.
func run(_ e: Engine, from t0: Double, seconds: Double, _ make: (Double) -> Frame) -> [(Double, Alert)] {
    var out: [(Double, Alert)] = []
    var t = t0
    while t < t0 + seconds { for a in e.process(make(t)) { out.append((t - t0, a)) }; t += 0.25 }
    return out
}

// 1. Sitting well for 10 minutes: zero alerts, 100% focus.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 600, good)
    check(a.isEmpty, "good posture produced alerts: \(a.map { $0.1.condition })")
    check(e.stats.score == 100 && e.stats.focused > 595, "score \(e.stats.score) focused \(e.stats.focused)")
}

// 2. Phone in hand with head down: first alert at 10s, repeats every 20s.
do {
    let e = Engine(baseline: base)
    _ = run(e, from: 0, seconds: 30, good)
    let a = run(e, from: 30, seconds: 45) { t in var f = good(t); f.pitch = 18; f.hands = 1; return f }
    check(a.count == 2 && a[1].0 >= 30 && a[1].0 < 30.5, "phone alerts \(a.count)")
    check(a.first.map { $0.0 >= 10 && $0.0 < 10.5 } == true, "first phone alert at \(a.first?.0 ?? -1)")
    check(a.allSatisfy { $0.1.condition == .phone }, "non-phone alert during phone use")
    check(e.stats.phoneEpisodes == 1, "phone episodes \(e.stats.phoneEpisodes)")
    check(e.status == .distracted(.phone), "status \(e.status)")
}

// 3. Phone recognised by the classifier alone (held up in front of face).
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 12) { t in var f = good(t); f.phoneConfidence = Int(t * 4) % 2 == 0 ? 0.6 : 0; return f }
    // Classifier runs every other frame; the dropout grace must bridge the gaps.
    check(a.count == 1 && a[0].1.condition == .phone, "classifier phone alerts \(a.map { $0.1.condition })")
}

// 4. A hand briefly on the chin with head down for 6s: no alert.
do {
    let e = Engine(baseline: base)
    var a = run(e, from: 0, seconds: 6) { t in var f = good(t); f.pitch = 15; f.hands = 1; return f }
    a += run(e, from: 6, seconds: 30, good)
    check(a.isEmpty, "brief hand-to-face triggered \(a.map { $0.1.condition })")
}

// 5. Looking away: nothing at 15s, alert at 20s.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 22) { t in var f = good(t); f.yaw = 40; return f }
    check(a.count == 1 && a[0].1.condition == .away, "away alerts \(a.map { $0.1.condition })")
    check(a.first.map { $0.0 >= 20 && $0.0 < 20.5 } == true, "away alert at \(a.first?.0 ?? -1)")
}

// 6. Glancing away for 20s, back for 5s, away 20s: episode resets, no alert.
do {
    let e = Engine(baseline: base)
    var a = run(e, from: 0, seconds: 15) { t in var f = good(t); f.yaw = -35; return f }
    a += run(e, from: 15, seconds: 5, good)
    a += run(e, from: 20, seconds: 15) { t in var f = good(t); f.yaw = -35; return f }
    check(a.isEmpty, "separate glances combined into an alert")
}

// 7. Detector flicker (face lost 1 frame in 6) doesn't reset the away timer.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 31) { t in
        var f = good(t); f.yaw = 45
        if Int(t * 4) % 6 == 0 { f.face = false; f.yaw = nil; f.body = false }
        return f
    }
    check(a.count == 1 && a[0].1.condition == .away, "flicker broke away detection: \(a.count)")
}

// 8. Slouching: posture alert at 60s with "slumped"; leaning in gives "leaning".
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 61) { t in var f = good(t); f.faceCenterY = 0.45; return f }
    check(a.count == 1 && a[0].1.condition == .posture && a[0].1.postureIssue == "slumped", "slump \(a)")
    check(a.first.map { $0.0 >= 60 } == true, "posture fired early")
    check(e.stats.focused > 59, "posture should not count as distraction")

    let e2 = Engine(baseline: base)
    let b = run(e2, from: 0, seconds: 61) { t in var f = good(t); f.faceHeight = 0.42; return f }
    check(b.count == 1 && b[0].1.postureIssue == "leaning", "lean \(b)")
    check(Copy.body(b[0].1).contains("leaning"), "lean copy")

    let e3 = Engine(baseline: base)
    let c = run(e3, from: 0, seconds: 61) { t in var f = good(t); f.neckRatio = 0.6; return f }
    check(c.count == 1 && c[0].1.postureIssue == "slumped", "neck slouch \(c)")
}

// 9. Without a baseline there are no posture alerts (no reference yet).
do {
    let e = Engine()
    let a = run(e, from: 0, seconds: 90) { t in var f = good(t); f.faceCenterY = 0.3; return f }
    check(!a.contains { $0.1.condition == .posture }, "posture alert without baseline")
}

// 10. Leaving the desk (turn, stand up so the face rises, gone): no alerts,
// counted as break, timers reset on return.
do {
    let e = Engine(baseline: base)
    var a = run(e, from: 0, seconds: 12) { t in var f = good(t); f.yaw = 40; return f }
    a += run(e, from: 12, seconds: 2) { t in var f = good(t); f.yaw = 40; f.faceCenterY = 0.75; return f }
    a += run(e, from: 14, seconds: 1) { t in Frame(t: t) }
    a += run(e, from: 15, seconds: 300) { t in Frame(t: t) }
    check(e.status == .absent, "status \(e.status)")
    check(e.stats.absent > 285, "absent \(e.stats.absent)")
    a += run(e, from: 315, seconds: 10) { t in var f = good(t); f.yaw = 40; return f }
    check(a.isEmpty, "absence or return produced alerts \(a.map { $0.1.condition })")
}

// 11. Head turned so far the face is lost but body still visible = away, not absent.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 31) { t in Frame(t: t, body: true) }
    check(a.count == 1 && a[0].1.condition == .away, "face-lost away \(a.map { $0.1.condition })")
}

// 12. Phone suppresses away: looking down at a phone is one alert type, not two.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 35) { t in var f = good(t); f.pitch = 30; f.hands = 2; return f }
    check(!a.contains { $0.1.condition == .away }, "phone use also fired away")
}

// 13. Calibration produces a baseline from medians and ignores face-less frames.
do {
    let e = Engine()
    e.beginCalibration(at: 0)
    var done: Baseline? = nil
    var t = 0.0
    while t <= 5.25 {
        var f = good(t); f.yaw = 5; f.pitch = 3
        if Int(t * 4) % 5 == 0 { f.face = false; f.yaw = nil }
        _ = e.process(f) { if case .screen(let b) = $0 { done = b } }
        t += 0.25
    }
    check(done != nil, "calibration never finished")
    check(e.baseline?.yaw == 5 && e.baseline?.faceCenterY == 0.55, "baseline \(String(describing: e.baseline))")
    check(e.status == .focused, "status after calibration \(e.status)")
}

// 16. Phone in hand, camera can't see it: face sinks low while facing forward.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 12) { t in var f = good(t); f.faceCenterY = 0.40; f.pitch = 4; return f }
    check(a.count == 1 && a[0].1.condition == .phone, "sunk-face phone \(a.map { $0.1.condition })")
}

// 17. Head goes down until the face slides off the bottom: phone, not a break.
do {
    let e = Engine(baseline: base)
    var a = run(e, from: 0, seconds: 2) { t in var f = good(t); f.faceCenterY = 0.12; return f }
    a += run(e, from: 2, seconds: 14) { t in Frame(t: t) }
    check(a.count == 1 && a[0].1.condition == .phone, "face-off-bottom \(a.map { $0.1.condition })")
    check(e.status == .distracted(.phone), "status \(e.status)")
}

// 18. Standing up (face leaves upward): a break, no alert.
do {
    let e = Engine(baseline: base)
    var a = run(e, from: 0, seconds: 2) { t in var f = good(t); f.faceCenterY = 0.85; return f }
    a += run(e, from: 2, seconds: 60) { t in Frame(t: t) }
    check(a.isEmpty && e.status == .absent, "leaving desk \(a.map { $0.1.condition }) \(e.status)")
}

// 19. Taught phone pose: matching it = phone; normal sitting still fine.
do {
    let e = Engine(baseline: base)
    e.phonePoses = [PhonePose(yaw: 15, pitch: -30, faceCenterY: 0.47, faceSeen: 1)]
    let a = run(e, from: 0, seconds: 11) { t in var f = good(t); f.yaw = 13; f.pitch = -27; f.faceCenterY = 0.48; return f }
    check(a.count == 1 && a[0].1.condition == .phone, "phone pose \(a.map { $0.1.condition })")
    let e2 = Engine(baseline: base)
    e2.phonePoses = e.phonePoses
    check(run(e2, from: 0, seconds: 120, good).isEmpty, "phone pose false positive")
}

// 20. Slight slump (inside posture band) is posture, not phone.
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 61) { t in var f = good(t); f.faceCenterY = 0.46; return f }
    check(a.count == 1 && a[0].1.condition == .posture, "slump vs phone \(a.map { $0.1.condition })")
}

// 21. Head tipped down while facing the screen = phone (main real-world signal).
do {
    let e = Engine(baseline: base)
    let a = run(e, from: 0, seconds: 11) { t in var f = good(t); f.pitch = 16; f.faceCenterY = 0.50; return f }
    check(a.count == 1 && a[0].1.condition == .phone, "tipped-down phone \(a.map { $0.1.condition })")
    // Looking up at the top of the screen (pitch negative) is not phone.
    let e2 = Engine(baseline: base)
    check(run(e2, from: 0, seconds: 30) { t in var f = good(t); f.pitch = -20; return f }.isEmpty, "looking up flagged")
}

// 22. Two taught poses: either one counts.
do {
    let e = Engine(baseline: base)
    e.phonePoses = [PhonePose(yaw: -25, pitch: 2, faceCenterY: 0.52, faceSeen: 1),
                    PhonePose(yaw: 25, pitch: 2, faceCenterY: 0.52, faceSeen: 1)]
    let a = run(e, from: 0, seconds: 11) { t in var f = good(t); f.yaw = 24; f.pitch = 3; f.faceCenterY = 0.52; return f }
    check(a.first?.1.condition == .phone, "second pose \(a.map { $0.1.condition })")
}

// 23. A 3s detection gap mid-phone doesn't end the alert ("Back on it" too early).
do {
    let e = Engine(baseline: base)
    _ = run(e, from: 0, seconds: 12) { t in var f = good(t); f.pitch = 18; return f }
    _ = run(e, from: 12, seconds: 3, good)
    check(e.status == .distracted(.phone), "dropped out of phone after 3s gap: \(e.status)")
    _ = run(e, from: 15, seconds: 6, good)
    check(e.status == .focused, "never recovered: \(e.status)")
}

// 24. Real-world case: keyboard glance tips the head down. With the keyboard
// calibrated, sustained keyboard looking is NOT phone; going further down is.
let kbBase: Baseline = {
    var b = base; b.pitch = -14; b.kbYaw = -5; b.kbPitch = 2; b.kbFaceCenterY = 0.45; return b
}()
func screenFrame(_ t: Double) -> Frame {
    Frame(t: t, face: true, body: false, yaw: 0, pitch: -14, faceCenterY: 0.55, faceHeight: 0.30)
}
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 60) { t in var f = screenFrame(t); f.yaw = -6; f.pitch = 3; f.faceCenterY = 0.44; return f }
    check(a.isEmpty, "keyboard look flagged: \(a.map { $0.1.condition })")
    let e2 = Engine(baseline: kbBase)
    let b = run(e2, from: 0, seconds: 11) { t in var f = screenFrame(t); f.pitch = 16; f.faceCenterY = 0.40; return f }
    check(b.first?.1.condition == .phone, "below keyboard not phone: \(b.map { $0.1.condition })")
}

// 25. Typing or mousing = working: never phone or away, whatever the head does.
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 60) { t in var f = screenFrame(t); f.pitch = 25; f.faceCenterY = 0.35; f.inputIdle = 0.5; return f }
    check(a.isEmpty, "typing flagged phone: \(a.map { $0.1.condition })")
    let e2 = Engine(baseline: kbBase)
    let b = run(e2, from: 0, seconds: 60) { t in var f = screenFrame(t); f.yaw = 45; f.inputIdle = 1; return f }
    check(b.isEmpty, "typing while turned flagged away")
    // Stop typing with head down: phone after 10s.
    let c = run(e, from: 60, seconds: 11) { t in var f = screenFrame(t); f.pitch = 25; f.faceCenterY = 0.35; f.inputIdle = 10; return f }
    check(c.first?.1.condition == .phone, "idle head-down not phone")
}

// 26. Keyboard glance must not count as slouching.
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 90) { t in var f = screenFrame(t); f.pitch = 1; f.faceCenterY = 0.46; f.inputIdle = 1; return f }
    check(a.isEmpty, "keyboard glance flagged \(a.map { $0.1.condition })")
}

// 27. Teaching a "phone pose" that is really the screen pose is rejected.
do {
    let e = Engine(baseline: kbBase)
    e.beginCalibration(at: 0, seconds: 6, step: .phone)
    var result: CalibrationResult?
    var t = 0.0
    while t <= 6.25 { _ = e.process(screenFrame(t)) { result = $0 }; t += 0.25 }
    if case .phone(let p, let why)? = result { check(p == nil && why != nil, "screen pose accepted as phone") }
    else { check(false, "no phone result") }
    check(e.phonePoses.isEmpty, "rejected pose was stored")
}

// 28. Keyboard calibration step fills in the keyboard fields.
do {
    let e = Engine(baseline: base)
    e.beginCalibration(at: 0, seconds: 4, step: .keyboard)
    var t = 0.0
    while t <= 4.25 { var f = good(t); f.pitch = 5; f.faceCenterY = 0.47; _ = e.process(f); t += 0.25 }
    check(e.baseline?.kbPitch == 5 && e.baseline?.kbFaceCenterY == 0.47, "kb calibration \(String(describing: e.baseline))")
}

// 29. Two screens: laptop straight ahead, ultrawide up and to the right.
let laptop = Zone(yawLo: -8, yawHi: 4, pitchLo: -24, pitchHi: -14, faceCenterY: 0.47, faceHeight: 0.30)
let ultrawide = Zone(yawLo: 5, yawHi: 35, pitchLo: -38, pitchHi: -28, faceCenterY: 0.44, faceHeight: 0.26)
let twoScreens: Baseline = {
    var b = Baseline(yaw: -2, pitch: -19, faceCenterY: 0.47, faceHeight: 0.30, neckRatio: nil)
    b.kbYaw = -4; b.kbPitch = 4; b.kbFaceCenterY = 0.38; b.zones = [laptop, ultrawide]; return b
}()
func at(_ t: Double, _ yaw: Double, _ pitch: Double, y: Double = 0.45, h: Double = 0.27) -> Frame {
    Frame(t: t, face: true, body: false, yaw: yaw, pitch: pitch, faceCenterY: y, faceHeight: h)
}
do {
    // Working on the ultrawide for 5 minutes, sweeping across it: nothing fires.
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 300) { t in at(t, 5 + 30 * (0.5 + 0.5 * sin(t / 7)), -33, y: 0.44, h: 0.26) }
    check(a.isEmpty, "ultrawide work flagged: \(a.map { $0.1.condition })")
    // Switching between both screens: nothing fires.
    let e2 = Engine(baseline: twoScreens)
    let b = run(e2, from: 0, seconds: 120) { t in Int(t) % 20 < 10 ? at(t, 0, -19, y: 0.47, h: 0.30) : at(t, 25, -33, y: 0.44, h: 0.26) }
    check(b.isEmpty, "switching screens flagged: \(b.map { $0.1.condition })")
}
do {
    // Turned far left, away from both screens: away at 20s.
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 21) { t in at(t, -40, -18) }
    check(a.count == 1 && a[0].1.condition == .away, "left of both screens \(a.map { $0.1.condition })")
    // Past the far edge of the ultrawide: away.
    let e2 = Engine(baseline: twoScreens)
    let b = run(e2, from: 0, seconds: 21) { t in at(t, 60, -30) }
    check(b.count == 1 && b[0].1.condition == .away, "right of ultrawide \(b.map { $0.1.condition })")
}
do {
    // Phone still detected below the keyboard on a two-screen setup.
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 11) { t in at(t, -2, 18, y: 0.30) }
    check(a.first?.1.condition == .phone, "phone with two screens \(a.map { $0.1.condition })")
    // Teaching an ultrawide pose as "phone" is rejected.
    check(e.rejection(PhonePose(yaw: 20, pitch: -33, faceCenterY: 0.44, faceSeen: 1)) != nil, "ultrawide accepted as phone")
}
do {
    // Posture on the ultrawide is judged against the ultrawide (face sits lower there).
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 90) { t in at(t, 20, -33, y: 0.44, h: 0.26) }
    check(a.isEmpty, "ultrawide posture false alarm")
    let e2 = Engine(baseline: twoScreens)
    let b = run(e2, from: 0, seconds: 61) { t in at(t, 20, -33, y: 0.35, h: 0.26) }
    check(b.first?.1.condition == .posture, "slump on ultrawide missed \(b.map { $0.1.condition })")
}
do {
    // Zone building: a sweep across a screen gives a box covering it; a stray glance is dropped.
    var fs = (0..<24).map { i in at(Double(i) / 4, 5 + Double(i), -33 + Double(i % 3)) }
    fs.append(at(6, 80, 10))
    let z = Engine.zone(from: fs)!
    check(z.yawLo <= 10 && z.yawHi >= 23 && z.yawHi < 40, "zone yaw \(z.yawLo)...\(z.yawHi)")
    check(z.pitchHi - z.pitchLo >= 8, "zone min width")
    // Full calibration flow: screen then other screen.
    let e = Engine()
    e.beginCalibration(at: 0, seconds: 4, step: .screen)
    var t = 0.0
    while t <= 4.25 { _ = e.process(at(t, 0, -19, y: 0.47)); t += 0.25 }
    e.beginCalibration(at: t, seconds: 6, step: .otherScreen)
    var ok: Bool?
    let t0 = t
    while t <= t0 + 6.25 { _ = e.process(at(t, 10 + (t - t0) * 4, -33)) { if case .otherScreen(let v) = $0 { ok = v } }; t += 0.25 }
    check(ok == true && e.baseline?.zones?.count == 2, "other-screen calibration \(String(describing: e.baseline?.zones))")
}

// 30. The real bug (2026-10-16 logs): head turned 70° aside with a hand in
// view was called "phone". It must be "away".
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 21) { t in var f = screenFrame(t); f.yaw = 71; f.pitch = -12; f.hands = 1; f.inputIdle = 20; return f }
    check(a.count == 1 && a[0].1.condition == .away, "turned + hand \(a.map { $0.1.condition })")
}
// Looking UP with a hand in view (e.g. hand on chin, reading the top of the screen) isn't phone.
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 30) { t in var f = screenFrame(t); f.pitch = -36; f.hands = 1; f.inputIdle = 20; return f }
    check(!a.contains { $0.1.condition == .phone }, "looking up + hand = phone")
}
// Turning aside until the face drops out of view = away, not phone.
do {
    let e = Engine(baseline: kbBase)
    var a = run(e, from: 0, seconds: 3) { t in var f = screenFrame(t); f.yaw = 50; f.faceCenterY = 0.40; f.inputIdle = 20; return f }
    a += run(e, from: 3, seconds: 20) { t in var f = Frame(t: t); f.inputIdle = 20; return f }
    check(a.count == 1 && a[0].1.condition == .away, "turned then lost \(a.map { $0.1.condition })")
}
// Real phone use still works: facing forward, head down, hand up.
do {
    let e = Engine(baseline: kbBase)
    let a = run(e, from: 0, seconds: 11) { t in var f = screenFrame(t); f.yaw = 2; f.pitch = 30; f.faceCenterY = 0.30; f.hands = 1; f.inputIdle = 20; return f }
    check(a.first?.1.condition == .phone, "phone regression \(a.map { $0.1.condition })")
}
// A wild calibration sweep can't make a zone that covers everything.
do {
    let fs = (0..<24).map { i in at(Double(i) / 4, -50 + Double(i) * 4.4, -40 + Double(i) * 1.3) }
    let z = Engine.zone(from: fs)!
    check(z.yawHi - z.yawLo <= 48.1 && z.pitchHi - z.pitchLo <= 28.1, "zone not capped \(z)")
}

// 14. Copy formatting.
check(Copy.duration(10) == "10s" && Copy.duration(60) == "1 min" && Copy.duration(95) == "1m 35s", "durations")
check(Copy.title(Alert(condition: .phone, seconds: 10, repeatCount: 5)) == "Phone. Down. Now.", "repeat title clamps")

// 15. Distraction time is tracked and the score drops.
do {
    let e = Engine(baseline: base)
    _ = run(e, from: 0, seconds: 60, good)
    _ = run(e, from: 60, seconds: 60) { t in var f = good(t); f.pitch = 20; f.hands = 1; return f }
    check(e.stats.score < 70 && e.stats.score > 55, "score \(e.stats.score)")
    check(e.stats.longestStreak >= 59, "streak \(e.stats.longestStreak)")
}

// 30. Playing with your hair while reading: hand up at your face, head tilted into it. Not phone.
do {
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 120) { t in
        var f = at(t, -2, Int(t) % 6 < 3 ? 8 : -10, y: 0.40)
        f.handTopY = 0.46; f.inputIdle = 30
        return f
    }
    check(a.isEmpty, "hair flagged \(a.map { $0.1.condition })")
    check(e.stats.focused > 115, "hair not focused \(e.stats.focused)")
}
// Hand covering the face for a moment (face lost): still here, not phone, not a break.
do {
    let e = Engine(baseline: twoScreens)
    _ = run(e, from: 0, seconds: 5) { t in var f = at(t, -2, -10, y: 0.40); f.handTopY = 0.42; f.inputIdle = 30; return f }
    let a = run(e, from: 5, seconds: 40) { t in
        var f = Frame(t: t); f.handTopY = 0.40; f.inputIdle = 30
        if Int(t) % 10 == 0 { f = at(t, -2, 0, y: 0.39); f.handTopY = 0.41; f.inputIdle = 30 }
        return f
    }
    check(a.isEmpty, "hand over face flagged \(a.map { $0.1.condition })")
    check(e.status == .focused, "hand over face status \(e.status)")
}
// Reading the bottom of the lowest screen is not "head down".
do {
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 60) { t in var f = at(t, -2, -16, y: 0.43); f.hands = 1; f.inputIdle = 30; return f }
    check(a.isEmpty, "bottom of screen flagged \(a.map { $0.1.condition })")
}
// A phone held low, hand below the face, head down: still phone.
do {
    let e = Engine(baseline: twoScreens)
    let a = run(e, from: 0, seconds: 11) { t in var f = at(t, -2, 6, y: 0.40); f.hands = 1; f.handTopY = 0.15; f.inputIdle = 30; return f }
    check(a.first?.1.condition == .phone, "low phone missed \(a.map { $0.1.condition })")
}

print(failures == 0 ? "all engine tests passed" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
