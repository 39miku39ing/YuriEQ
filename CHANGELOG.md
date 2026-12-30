# YuriEQ 更新发布记录 (Release Notes)

## [1.0.2] - 2026-11-21

### 🔋 后台功耗彻底优化（闲置 ~0.0% CPU）
- **Apple Music 日志流按需启停 (`LogStreamMonitor`)**：
  - 彻底告别后台 `/usr/bin/log stream` 24 小时常驻轮询（实测原先单进程常驻 4.3% CPU）。
  - 增加 `--process Music` 内核级进程过滤，且仅在 Apple Music 真实播放时启动，暂停超过 15 秒或退出后自动销毁子进程，配合 `log show --last 5s` 回溯确保不漏帧。
- **CoreAudio Process Tap 智能旁路与 15 秒闲置休眠 (`EQBridgeEngine`)**：
  - 当均衡器处于 `Flat (原音直通)` 且频谱窗口关闭时，自动挂起 Process Tap，让音频硬件直通并允许外接 USB DAC 进入低功耗待机（消除 `coreaudiod` / `usbaudiod` ~6.1% 无效空转）。
  - 即使开启自定义 EQ 预设，当全系统持续静音 15 秒且无外部进程活跃输出时，自动进入零功耗休眠；任一播放器发声或打开频谱面板时毫秒级无感唤醒。
- **网易云嗅探器事件驱动改造 (`NeteaseSniffer`)**：
  - 改用 `NSWorkspace` 监听应用启动/退出事件，网易云未打开时彻底取消定时唤醒（0 唤醒）。

### 🔇 切换采样率爆音（Pop/Click）物理级根治
- **切频期间保持 `.muted` Tap 静音屏障不销毁**：
  - 修复此前切频前销毁 `tapID` 导致系统解除静音、满音量原始音频瞬间泄漏撞击正处于时钟切换中的 DAC 产生连环爆音的根本原因。
  - 现采用 5 阶段过渡：同步等待 25ms 余弦淡出归零 ➔ 仅重建聚合设备/晶振并全程保留 `.muted` 静音屏障 ➔ 80ms USB DAC PLL 时钟稳锁缓冲 ➔ 40ms 绝对零电平静音预热 + 35ms 平滑余弦淡入。
- **消除多余默认设备重绑风暴 (`CoreAudioHardware`)**：
  - `setDefaultOutputDevice` 增加幂等拦截；原生 Process Tap 模式下不再触碰系统默认输出设备属性。
- **淡出状态跨线程原子化 (`EQDSPProcessor`)**：
  - 引入独立 `os_unfair_lock` 保护 `FadeState` 读写与 IO 线程完成确认，彻底消除波形中途截断爆音。

---

## [1.0.1] - 2026-11-15

### 🚀 全新特性 (New Features)
- **项目全新命名**：正式由 `MacAutoRate` 重命名为 **`YuriEQ`**，定位为 macOS 平台顶级的 64-bit 硬件级母带均衡器与全局动态采样率免 SRC 控制中枢。
- **网易云音乐（NeteaseMusic）全自动免 SRC 智能嗅探引擎**：
  - 基于 macOS XNU 内核 `<libproc.h>` 文件描述符嗅探（`proc_pidinfo` + `proc_pidfdinfo`），彻底攻克网易云缓存命中无法被文件系统写入事件捕获的技术痛点。
  - 双轨音频格式解析架构：
    - **主轨（直读流式解密）**：通过 POSIX 接口读取音轨头，执行字节级 `0xA3` 异或解密，毫秒级提取 FLAC `STREAMINFO` 块的 20-bit 物理采样率、位深与声道数。
    - **副轨（智能标签推断回退）**：针对 macOS TCC 对 `~/Library/Containers/` 跨 App 沙盒保护，智能解析网易云缓存标签（`3999` ➔ 96k/24b Hi-Res、`1999` ➔ 48k/24b Hi-Res、`999` ➔ 44.1k/16b SQ、`320/128` ➔ 44.1k MP3），未授权完全磁盘访问时仍可自动跟随切频。
  - 智能前置 `ID3v2` 标签跳过：集成 28-bit Synchsafe 长度计算与 `pread` 偏移定位，完美识别国内音源中前置 ID3v2 的 96k/24b Hi-Res FLAC 曲目。
  - 切歌缓冲微秒级防抖（Debounce）：增加连续确认周期（Threshold = 2），避免歌曲无缝切换或网络缓冲瞬间 DAC 硬件发生多余的二次抽动。
  - 严格时序锁：MediaRemote 异步元数据回调派发至嗅探专有队列，校验音轨 Token，消除切歌后旧元数据竞态篡改。

### 🎛 音频与均衡器优化 (Audio & DSP)
- **31 段 64-bit 硬件级 CoreAudio Master EQ**：
  - 基于 macOS 14.2+ 原生 CoreAudio Process Tap 技术，零虚拟声卡延迟、零麦克风权限要求、无系统橙色录音圆点。
  - 31 个 ISO 标准中心频段（20 Hz ~ 20 kHz），64 位双精度浮点 IIR Biquad 滤波器。
- **60 FPS vDSP 实时频谱分析仪**：
  - 采用 Apple Accelerate 框架 vDSP 快速傅里叶变换（FFT），对数频率分布与物理重力衰减。
- **动态采样率硬件直通仲裁系统（RateArbiter）**：
  - 无缝支持 Apple Music (Lossless & Hi-Res Lossless 44.1k ~ 192kHz) 与网易云音乐。
  - 硬件防抖防爆音机制与 DAC 支持能力动态协商。

### 🔒 权限与用户交互 (Permissions & UX)
- **状态栏完全磁盘访问权限引导**：
  - 当检测到网易云播放且尚未授予权限时，菜单栏动态显示高亮提醒，点击即可直达系统设置并高亮选择 YuriEQ.app。
- **CLI 命令行重构**：
  - 全新 `yurieq` 命令行工具链，支持 `yurieq run`、`yurieq status`、`yurieq eq`、`yurieq set <rate>`、`yurieq version`。

---

## [1.0.0] - 2026-11-15
- 初始版本发布，提供 Apple Music 动态采样率直通与 CoreAudio Process Tap 31 段高保真均衡器基础功能。
