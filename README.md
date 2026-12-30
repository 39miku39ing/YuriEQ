<div align="center">

# YuriEQ

**简体中文** | [English](README_EN.md) | [日本語](README_JA.md) | [한국어](README_KO.md)

[![Release](https://img.shields.io/github/v/release/39miku39ing/YuriEQ?style=flat-square)](https://github.com/39miku39ing/YuriEQ/releases)
[![License: MIT](https://img.shields.io/github/license/39miku39ing/YuriEQ?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-13.0%2B%20(Universal%202)-000000?style=flat-square&logo=apple)](#环境要求)
[![CI](https://img.shields.io/github/actions/workflow/status/39miku39ing/YuriEQ/build.yml?style=flat-square&label=Build)](https://github.com/39miku39ing/YuriEQ/actions)

**原生 macOS 全局动态采样率免 SRC 切换 & 31 段 64-bit 高保真母带均衡器**  
*Native macOS Bit-Perfect Dynamic Sample Rate Switcher & 31-Band 64-bit Master Equalizer*

</div>

---

## 核心特性

1. **全自动动态采样率直通（消除 macOS SRC 重采样）**
   - 自动追踪 **Apple Music**（Lossless / Hi-Res Lossless 44.1 kHz ~ 192 kHz）与 **网易云音乐**（通过 `<libproc.h>` 嗅探缓存音轨头、支持 `0xA3` 异或解密解析 FLAC `STREAMINFO` / ID3v2 / MP3，以及无全盘权限时的缓存标签回退）。
   - 根据当前播放音源实时与外置 USB DAC / 本机音频硬件协商匹配真实物理采样率与位深，防止 CoreAudio 强制重采样。
2. **物理级无爆音切频过渡（Zero-Pop Switching）**
   - 切频期间保持 CoreAudio Process Tap `.muted` 静音屏障，采用 5 阶段过渡：25ms 余弦淡出 → 硬件时钟切换 → 80ms USB DAC PLL 稳锁缓冲 → 40ms 零电平预热 → 35ms 余弦淡入，彻底消除 DAC 切频爆音（Pop/Click）。
3. **31 段 64-bit 硬件级 Master EQ & 60 FPS 实时频谱**
   - 基于 macOS 14.2+ 原生 **CoreAudio Process Tap**，无需虚拟声卡、无需麦克风权限、无系统橙色录音小圆点；底层采用 C11 原子无锁环缓冲（`CLockFreeAtomics`）与 64 位双精度浮点 IIR Biquad 滤波器。
   - 31 段 ISO 标准中心频段（20 Hz ~ 20 kHz），支持自定义配置管理、按输出设备独立记忆 EQ、点击数值精准输入 dB，内置 Apple Accelerate `vDSP` 60 FPS 实时频谱分析仪。
4. **极致低功耗事件驱动（闲置 ~0.0% CPU）**
   - `Flat` 直通模式且频谱窗关闭时自动旁路 Process Tap，允许外置 USB DAC 正常休眠；自定义 EQ 静音 15 秒自动零功耗待机，播放时毫秒级无感唤醒。
   - Apple Music 日志流与网易云嗅探器均按需启停，闲置零后台轮询。
5. **菜单栏常驻 + 完整 CLI 工具链**
   - 支持 `yurieq run`、`yurieq status`、`yurieq eq`、`yurieq set <rate>`、`yurieq version`。

---

## 环境要求

- **系统**：macOS 13.0+（CoreAudio Process Tap 无虚拟声卡 EQ 需 **macOS 14.2+**；旧版系统支持 BlackHole 回退）
- **架构**：Universal 2（Apple Silicon `arm64` + Intel `x86_64` 原生支持）

## 安装与使用

1. 前往 [Releases](https://github.com/39miku39ing/YuriEQ/releases) 下载 `YuriEQ-v*-Universal.dmg`，将 `YuriEQ.app` 拖入 `/Applications`。
2. 首次打开若提示未签名（ad-hoc 签名开源构建），在终端执行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/YuriEQ.app
   ```
3. 启动后按菜单栏引导授予 **自动化（AppleEvents）** 与 **系统音频捕获** 权限；如需网易云音乐物理帧头解析，可按需开启 **完全磁盘访问** 权限。

## 从源码构建与测试

```bash
# 运行全部 15 项单元测试
swift test

# 编译 Universal 2 App 并打包为 DMG（输出至 dist/）
./scripts/build_release.sh
```

## 开源协议

基于 [MIT License](LICENSE) 开源。
