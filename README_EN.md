<div align="center">

# YuriEQ

[简体中文](README.md) | **English** | [日本語](README_JA.md) | [한국어](README_KO.md)

[![Release](https://img.shields.io/github/v/release/39miku39ing/YuriEQ?style=flat-square)](https://github.com/39miku39ing/YuriEQ/releases)
[![License: MIT](https://img.shields.io/github/license/39miku39ing/YuriEQ?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-13.0%2B%20(Universal%202)-000000?style=flat-square&logo=apple)](#requirements)
[![CI](https://img.shields.io/github/actions/workflow/status/39miku39ing/YuriEQ/build.yml?style=flat-square&label=Build)](https://github.com/39miku39ing/YuriEQ/actions)

**Native macOS Dynamic Sample Rate Switcher & 31-Band 64-bit Master Equalizer**

</div>

---

## Key Features

1. **Automatic Bit-Perfect Sample Rate Switching (Bypass CoreAudio SRC)**
   - Automatically tracks **Apple Music** (Lossless / Hi-Res Lossless 44.1 kHz – 192 kHz) and **NetEase Cloud Music** (via `<libproc.h>` file-descriptor sniffing, `0xA3` XOR stream header decryption for FLAC `STREAMINFO` / ID3v2 / MP3, plus sandbox-safe cache-tag fallback).
   - Dynamically negotiates physical sample rate and bit depth with your external USB DAC or built-in audio hardware to avoid unwanted OS resampling.
2. **Zero-Pop Hardware Rate Transitions**
   - Keeps the CoreAudio Process Tap `.muted` barrier intact during clock changes with a 5-stage pipeline: 25ms cosine fade-out → hardware clock switch → 80ms USB DAC PLL settle buffer → 40ms zero-level warm-up → 35ms cosine fade-in, eliminating switching pops/clicks.
3. **31-Band 64-bit Master EQ & 60 FPS vDSP Spectrum Analyzer**
   - Powered by native **macOS 14.2+ CoreAudio Process Tap** — no virtual sound card latency, no microphone permission prompt, and no orange recording indicator.
   - Lock-free C11 atomic SPSC audio ring buffer (`CLockFreeAtomics`), 64-bit double-precision IIR Biquad filters across 31 ISO center frequencies (20 Hz – 20 kHz), per-device EQ profile memory, inline dB editing, and an Apple Accelerate `vDSP` 60 FPS FFT spectrum analyzer.
4. **Ultra-Low Power Event-Driven Engine (~0.0% Idle CPU)**
   - Automatically bypasses the Process Tap in `Flat` mode when the spectrum window is closed so external USB DACs can sleep; enters zero-power standby after 15s of silence and wakes seamlessly on playback.
5. **Menu Bar App + Full CLI Toolchain**
   - Supports `yurieq run`, `yurieq status`, `yurieq eq`, `yurieq set <rate>`, and `yurieq version`.

---

## Requirements

- **OS**: macOS 13.0+ (native driverless CoreAudio Process Tap EQ requires **macOS 14.2+**; BlackHole fallback available on older systems)
- **Architecture**: Universal 2 (`arm64` Apple Silicon + `x86_64` Intel)

## Installation

1. Download `YuriEQ-v*-Universal.dmg` from [Releases](https://github.com/39miku39ing/YuriEQ/releases) and drag `YuriEQ.app` into `/Applications`.
2. Since release binaries are ad-hoc signed, clear quarantine on first launch if macOS warns:
   ```bash
   xattr -dr com.apple.quarantine /Applications/YuriEQ.app
   ```
3. Grant **Automation (AppleEvents)** and **System Audio Capture** permissions when prompted (optional **Full Disk Access** enables direct header decoding for NetEase Cloud Music Hi-Res cache files).

## Build & Test from Source

```bash
# Run all 15 unit tests
swift test

# Build Universal 2 app bundle and compressed DMG into dist/
./scripts/build_release.sh
```

## License

Licensed under the [MIT License](LICENSE).
