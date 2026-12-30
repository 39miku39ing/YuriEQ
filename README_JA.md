<div align="center">

# YuriEQ

[简体中文](README.md) | [English](README_EN.md) | **日本語** | [한국어](README_KO.md)

[![Release](https://img.shields.io/github/v/release/39miku39ing/YuriEQ?style=flat-square)](https://github.com/39miku39ing/YuriEQ/releases)
[![License: MIT](https://img.shields.io/github/license/39miku39ing/YuriEQ?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-13.0%2B%20(Universal%202)-000000?style=flat-square&logo=apple)](#動作環境)

**macOS ネイティブ動的サンプルレート自動切替 & 31 バンド 64-bit マスターイコライザー**

</div>

---

## 主な機能

1. **自動ビットパーフェクト・サンプルレート切替（CoreAudio SRC 回避）**
   - **Apple Music**（ロスレス / ハイレゾロスレス 44.1 kHz ～ 192 kHz）および **NetEase Cloud Music** の再生音源を自動検出し、外付け USB DAC やオーディオデバイスの物理サンプルレートを自動切替します。
2. **ポップノイズ完全抑止の 5 段階クロック切替**
   - クロック切替中も CoreAudio Process Tap の `.muted` ミュートバリアを維持し、25ms コサインフェードアウト → ハードウェア切替 → 80ms USB DAC PLL 安定待ち → 40ms 無音ウォームアップ → 35ms フェードインで切替時のポップ/クリックノイズを防止します。
3. **31 バンド 64-bit マスター EQ & 60 FPS vDSP スペクトラムアナライザー**
   - **macOS 14.2+ CoreAudio Process Tap** ネイティブ実装により、仮想オーディオデバイス不要・マイク権限不要・システム録音インジケーター非表示で動作。
   - C11 アトミック・ロックフリーリングバッファ（`CLockFreeAtomics`）、64-bit 倍精度 IIR Biquad フィルタ（ISO 31 バンド 20 Hz ～ 20 kHz）、出力デバイス別プロファイル記憶、Accelerate `vDSP` 60 FPS FFT スペクトラムを搭載。
4. **超低消費電力イベント駆動（待機時 CPU 約 0.0%）**
   - `Flat` モードかつスペクトラム非表示時は Process Tap を自動バイパスし、外付け USB DAC の省電力スリープを妨げません。15 秒無音で自動スリープし、再生再開時に瞬時復帰します。
5. **メニューバー常駐 + CLI ツール**
   - `yurieq run` / `yurieq status` / `yurieq eq` / `yurieq set <rate>` / `yurieq version` に対応。

---

## 動作環境

- **OS**：macOS 13.0 以降（仮想ドライバ不要の Process Tap EQ は **macOS 14.2 以降** 必須）
- **アーキテクチャ**：Universal 2（Apple Silicon `arm64` / Intel `x86_64`）

## インストール

1. [Releases](https://github.com/39miku39ing/YuriEQ/releases) から `YuriEQ-v*-Universal.dmg` をダウンロードし、`YuriEQ.app` を `/Applications` にコピーします。
2. 初回起動時に警告が出る場合は、ターミナルで以下を実行してください：
   ```bash
   xattr -dr com.apple.quarantine /Applications/YuriEQ.app
   ```

## ソースからビルド・テスト

```bash
swift test
./scripts/build_release.sh
```

## ライセンス

[MIT License](LICENSE) の下で公開されています。
