# Velar Core

System-wide room correction for macOS.

Velar Core takes everything your Mac plays, applies your room correction and sends it to your
speakers, headphones or audio interface.

```
Apps → BlackHole → Velar Core → speakers
```

## Features

- Convolution with WAV impulse responses (REW, Acourate, DRC …) or a parametric EQ
- Rooms and multi-way speaker systems with crossovers
- Loudness-matched bypass for fair A/B comparison
- LUFS metering, spectrum analyzer and goniometer
- MIDI control and menu bar access
- Universal app for Apple Silicon and Intel, macOS 13 or later

## Installation

1. Install BlackHole 2ch: `brew install blackhole-2ch`
2. Download the DMG from [Releases](https://github.com/velar-audio/velar-core/releases) and drag
   Velar Core into Applications.
3. The app is not notarized. On first launch, right-click › Open (macOS 13/14), or go to
   System Settings › Privacy & Security › Open Anyway (macOS 15+).

## Build from source

```bash
git clone https://github.com/velar-audio/velar-core.git
cd velar-core
bash build_app.sh
```

Requires Xcode or the Command Line Tools (`xcode-select --install`).

## License

GPL-3.0-or-later. Contains code from libebur128 (MIT), see `THIRD_PARTY_NOTICES.md`.
