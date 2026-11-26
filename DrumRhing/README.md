# Drum Rhing — native iOS app

Drum Rhing rebuilt as a fully native iPhone/iPad app: SwiftUI interface, AVAudioEngine audio, CoreMIDI and on-device speech. No web view, and no HTML is shipped in the app.

## Getting it onto your phone

1. Push to this repo, or open **Actions → Drum Rhing iOS app → Run workflow**.
2. When the run goes green, download `DrumRhing.ipa` from **Releases** (or from the run's *Artifacts*, which comes zipped).
3. Open the `.ipa` in **Sideloadly**, enter your Apple ID and install it.
4. On the phone: *Settings → General → VPN & Device Management* → trust your Apple ID. A free Apple ID needs re-signing every 7 days.

## What's in it

| Screen | Features |
|---|---|
| **Studio** | Take header, Play / Pause / Resume, Pattern · Source loop · Full mix monitor, spinning rhythm orbit, paged step sequencer with sound pads, undo/redo, swing & humanize, Add a fill / Return, Ransom Note, Phrase punch-in lane (drag clips, snap, nudge, duck the beat), starter groove with tap tempo |
| **Capture** | Record a take (20 s max) with level meter, import audio (WAV/AIFF/MP3/M4A), BPM / hits / confidence, raw waveform (tap to move the downbeat), warped loop, pattern lane (tap to change sound / mute, + Add, Erase, 🎲 chance), loop/pattern/mix transports and levels, loop setup (mic, output route, sensitivity, bars, time signature, BPM + mode, tightness, groove, Rebuild) |
| **Sound lab** | Detect into 2–6 sounds, grid, as-recorded vs one-sample hits, quantize/swing/humanize, per-sound pitch, attack, length, pan, drive, level, reverse, source length + fork to new sound, duplicate/remove; master chain (7-band EQ, compressor, filter, drive, ping-pong delay, reverb, width, auto-pan); 25-key performance keyboard with transport/loop key assignment and four mod wheels |
| **Projects** | Loop / Pattern / Mix WAV export, performance render (30 s – 4 min, BPM retarget, static ↔ evolve), save/load `.drhing.json` projects (compatible with the web version), loop bank with MIDI keys and sync launch, clear take |
| **Everywhere** | Voice commands ("play", "stop", "record", "more swing", "make it lo-fi", "save this loop"…), USB/Bluetooth MIDI keyboards, plays with the silent switch on, keeps playing in the background, exports land in **Files → Drum Rhing** |

## How it's built

```
DrumRhing/
  Packages/DrumRhingCore/   pure-Swift engine: onset/BPM detection, loop cutting, groove warp,
                            classifier, Ransom Note, master FX (biquads, compressor, FFT reverb…),
                            real-time sequencer, offline renderer, project files, voice-command parser
  App/                      SwiftUI app: AudioHost (AVAudioEngine), StudioModel, MIDI, speech, views
  project.yml               XcodeGen spec (CI generates the .xcodeproj)
```

The core's algorithms are ported line-for-line from the original JavaScript. `Tests/DrumRhingCoreTests/ParityTests.swift` checks the Swift results against the original JS run in Node on the same recording (`Fixtures/make-fixtures.js`). To run the tests on any machine with Swift: `swift test --package-path DrumRhing/Packages/DrumRhingCore`.

To build locally on a Mac: `brew install xcodegen && cd DrumRhing && xcodegen generate && open DrumRhing.xcodeproj`.
