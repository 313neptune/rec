# Drum Rhing — iOS app

A native iPhone/iPad app wrapping `Resources/www/index.html` (Drum Rhing) in a full-screen WKWebView. It runs offline, with no browser UI.

## Getting the app onto your phone

1. Push to this repo, or open **Actions → Drum Rhing iOS app → Run workflow**.
2. When the run finishes, download `DrumRhing.ipa` from **Releases** (or from the run's *Artifacts*; that one comes zipped, so unzip it first).
3. Open the `.ipa` in **Sideloadly**, enter your Apple ID and install it.
4. On the phone, go to *Settings → General → VPN & Device Management* and trust your Apple ID. With a free Apple ID, re-sign from Sideloadly every 7 days.

## Updating Drum Rhing

Replace `DrumRhing/Resources/www/index.html` with the new HTML and push. A fresh `.ipa` gets built automatically.

## What the native shell adds

| Feature | How |
|---|---|
| Microphone recording | `NSMicrophoneUsageDescription`, and the mic is granted to the app's own origin |
| Plays with the silent switch on | `AVAudioSession` category `.playAndRecord`, routed to the speaker |
| Exports (WAV, `.drhing.json` projects) | Fills in the `window.pywebview.api.save_file` hook that Drum Rhing already checks for. Files are saved to **Files → On My iPhone → Drum Rhing** and the share sheet opens |
| Open saved projects / import audio | Standard iOS file picker |
| USB / Bluetooth MIDI keyboards | Web MIDI input built on CoreMIDI (WebKit has no Web MIDI) |
| Screen stays awake | Idle timer is off while the app is open |
| Keeps playing in background | `UIBackgroundModes: audio` |

## Layout

```
DrumRhing/
  project.yml            XcodeGen spec (the CI generates the .xcodeproj)
  Sources/               Swift: app delegate, web view, file/MIDI bridges
  Resources/www/         the web app (index.html + rhing-bus.js stub)
  Resources/Assets.xcassets/AppIcon.appiconset   icon rendered from the page's favicon
```

To build locally on a Mac: `brew install xcodegen && cd DrumRhing && xcodegen generate && open DrumRhing.xcodeproj`.
