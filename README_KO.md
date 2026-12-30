<div align="center">

# YuriEQ

[简体中文](README.md) | [English](README_EN.md) | [日本語](README_JA.md) | **한국어**

[![Release](https://img.shields.io/github/v/release/39miku39ing/YuriEQ?style=flat-square)](https://github.com/39miku39ing/YuriEQ/releases)
[![License: MIT](https://img.shields.io/github/license/39miku39ing/YuriEQ?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-13.0%2B%20(Universal%202)-000000?style=flat-square&logo=apple)](#시스템-요구-사항)

**네이티브 macOS 동적 샘플레이트 자동 전환 & 31밴드 64-bit 마스터 이퀄라이저**

</div>

---

## 주요 기능

1. **자동 비트 퍼펙트 샘플레이트 전환 (CoreAudio SRC 우회)**
   - **Apple Music**(무손실 / 고해상도 무손실 44.1 kHz ~ 192 kHz) 및 **NetEase Cloud Music**의 음원 샘플레이트를 실시간 감지하여 외장 USB DAC 및 오디오 장치의 물리 샘플레이트를 자동으로 맞춥니다.
2. **팝/클릭 노이즈 차단 5단계 전환 파이프라인**
   - 클록 전환 중에도 CoreAudio Process Tap의 `.muted` 배리어를 유지하고, 25ms 코사인 페이드아웃 → 클록 전환 → 80ms USB DAC PLL 안정화 → 40ms 무음 프리워밍 → 35ms 페이드인으로 팝 노이즈를 근본적으로 차단합니다.
3. **31밴드 64-bit 마스터 EQ & 60 FPS vDSP 스펙트럼**
   - **macOS 14.2+ CoreAudio Process Tap** 기반 구현으로 가상 오디오 드라이버 불필요, 마이크 권한 불필요, 주황색 녹음 표시등 미표시.
   - C11 락프리 링버퍼(`CLockFreeAtomics`), 64비트 배정밀도 IIR Biquad 필터(ISO 31밴드 20 Hz ~ 20 kHz), 출력 장치별 EQ 프리셋 자동 기억, Apple Accelerate `vDSP` 60 FPS 스펙트럼 분석기 내장.
4. **초저전력 이벤트 기반 동작 (유휴 시 ~0.0% CPU)**
   - `Flat` 직통 모드 및 스펙트럼 창 닫힘 시 Process Tap 자동 바이패스로 외장 USB DAC의 절전 대기를 지원하며, 15초 무음 시 자동 절전 후 재생 즉시 복귀합니다.
5. **메뉴 막대 앱 + CLI 지원**
   - `yurieq run`, `yurieq status`, `yurieq eq`, `yurieq set <rate>`, `yurieq version` 지원.

---

## 시스템 요구 사항

- **OS**: macOS 13.0 이상 (네이티브 Process Tap EQ는 **macOS 14.2 이상** 필요)
- **아키텍처**: Universal 2 (Apple Silicon `arm64` + Intel `x86_64`)

## 설치 방법

1. [Releases](https://github.com/39miku39ing/YuriEQ/releases)에서 `YuriEQ-v*-Universal.dmg`를 다운로드하여 `YuriEQ.app`을 `/Applications`로 복사합니다.
2. 최초 실행 시 보안 경고가 나타나면 터미널에서 아래 명령을 실행합니다:
   ```bash
   xattr -dr com.apple.quarantine /Applications/YuriEQ.app
   ```

## 소스 빌드 및 테스트

```bash
swift test
./scripts/build_release.sh
```

## 라이선스

[MIT License](LICENSE)를 따릅니다.
