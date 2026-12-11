# Committed

A macOS deep-work app that keeps you honest. Turn on a focus session and it uses your Mac's camera, analysed entirely on the device with Apple's Vision framework, to notice when you pick up your phone, look away from the screen for too long, or slump in your chair. It also notices when you drift on the Mac itself, sitting in a distracting app or hopping between apps. It pulls today's to-dos from Notion and tells you, in plain numbers, whether you'll finish them at your real pace.

**Privacy by design:** camera frames are analysed in memory about four times a second and dropped immediately. Nothing is recorded, saved or sent anywhere. Browser tabs are read only during a session, only to tell a work video from a distraction, and only after macOS asks your permission.

## What it does

- **Phone, away and posture alerts.** Each has its own look: a red card and screen glow for the phone, orange for looking away, purple for drifting on the Mac, a small amber card for posture. Alerts float above full-screen apps, never take keyboard focus, and clear when you're back on track.
- **Calibrated to you.** A short calibration learns how you sit, where your screens are (including a second or ultrawide display) and where your head goes when you glance at the keyboard. You can also teach it your own "on my phone" pose.
- **Typing means working.** Keyboard or mouse activity always counts as work, whatever your head is doing.
- **Today's plan, honestly judged.** Reads a Notion to-do database (it works out the title, done, estimate and date fields on its own), compares the list to the clock and your measured focus rate, and gives a straight verdict such as "At this pace you finish 3 of 7". Ticking a task off here ticks it off in Notion.
- **Celebrations.** Snow falls across the screen for every full hour of focus and, briefly, when you finish a task.
- Lives in the menu bar; **⌃⌥⌘F** starts or stops a session from anywhere.

## How it's built

Swift (AppKit and SwiftUI) with no third-party dependencies, about 4,000 lines. Built by **Ali Efe Dinler** with **Claude Code**: Ali Efe designed the behaviour, used it himself, and turned real false alarms from his own logs into fixes. Claude Code wrote the code.

The decision logic is kept separate from the camera so it can be tested without one:

| File | Role |
|---|---|
| `Sources/Watcher.swift` | Camera and Vision: turns each frame into a `Frame` (face, head angles, body pose, hands, phone confidence) |
| `Sources/Engine.swift` | Pure decision engine: turns a stream of frames into alerts. No camera, no UI |
| `Sources/Plan.swift` | Pace verdict and on-Mac drift detection. Pure Foundation |
| `Sources/Notion.swift` | Reads and updates a Notion to-do database |
| `Sources/Overlay.swift`, `Ask.swift`, `Snow.swift` | Click-through on-screen alerts, the "Is this work?" card, the celebration |
| `Sources/Panel.swift`, `App.swift` | The window, menu bar item, settings and session control |

**Tests** (`tests/`) feed the engine synthetic frames and check real scenarios: a phone in hand alerts at 10 seconds, a hand on the chin for 6 seconds doesn't, a one-frame detector flicker doesn't reset a timer, glancing at the keyboard isn't slouching, standing up is a break and not "looking away". Several tests reproduce real false alarms taken from the app's own logs, such as playing with your hair while reading being flagged as phone use. A second suite checks the pace verdicts and drift rules.

## Build and run

macOS 14 or later, with Xcode Command Line Tools.

```bash
tools/test     # run the engine and plan tests (no camera needed)
tools/build    # build and install /Applications/Committed.app
```

Then open Committed from Applications or Spotlight and allow camera access when macOS asks.

**Notion (optional):** create an internal integration at notion.so/profile/integrations, share your to-do database with it, and paste the secret and the database link into the app. The secret is stored only in `~/.committed/notion.json` on your Mac and is never in this repository.
