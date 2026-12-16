# VideoRepair Offline

**Repair damaged MP4 videos locally on your Mac. No uploads. No account.**

**在 Mac 上离线抢救损坏的 MP4 视频，无需上传，无需注册。**

[English](#english) · [简体中文](#简体中文) · [Download / 下载](https://github.com/JohnsonGarden/VideoRepair-Offline/actions/runs/49818482783/artifacts/17010528065)

![macOS](https://img.shields.io/badge/macOS-13%2B-blue)
![Architecture](https://img.shields.io/badge/architecture-Apple%20Silicon-lightgrey)
![Version](https://img.shields.io/badge/version-0.4.0-blue)
![License](https://img.shields.io/badge/app%20license-MIT-green)

## English

VideoRepair Offline is a native SwiftUI utility for recovering damaged MP4 files, including files that fail with `moov atom not found`. It combines FFmpeg, Untrunc and independent ISO BMFF / H.264 reconstruction algorithms. All repair operations run locally.

### Features

- Automatic repair: lossless remux, corrupt-packet skipping, deep container recovery and optional reference-based repair.
- Read-only binary diagnostics: box boundaries, sample-table candidates, zero-byte ratio and sampled entropy.
- Rebuild missing movie metadata from surviving track indexes while preserving media offsets.
- Reference-free H.264 reconstruction from surviving audio, chunk and sync-sample tables when strict validation succeeds.
- Full audio/video decoding before export; never overwrite the original.
- No runtime downloads, analytics, accounts, cloud processing or automatic updates.

### Real-world validation — v0.4.0

A previously unplayable 567.69 MB MP4 with missing movie metadata was recovered without a reference video. The algorithm reconstructed 22,310 H.264 frames and 69,723 audio samples; all 744 IDR positions matched the surviving sync table. Full decoding passed, and the user confirmed audio and seeking worked. Estimated duration: 24 min 47 sec. This is one verified case, not a universal success rate or proof of byte-for-byte recovery.

### Download and use

Requires Apple Silicon and macOS 13 or later. Input MP4 limit: 1 GiB.

1. Download the [v0.4.0 CI artifact](https://github.com/JohnsonGarden/VideoRepair-Offline/actions/runs/49818482783/artifacts/17010528065) (GitHub sign-in may be required).
2. Extract the ZIP, open the DMG and copy the app to Applications.
3. Select a damaged MP4 and a local, non-synced output directory.
4. Choose automatic repair (自动) or deep container recovery (深度容器抢救). Add a healthy reference from the same device only if needed.
5. Start repair and verify playback, duration, seeking and audio synchronization in the exported file.

The app is ad-hoc signed, not notarized or Developer ID signed. Gatekeeper may block it. Prefer a verified local build; do not disable Gatekeeper globally. Keep the original file and a backup.

### Recovery strategies and limitations

| Strategy | Requirements |
| --- | --- |
| Remux / skip corrupt packets | Readable container and usable media packets |
| Prefix recovery | Contiguous valid mdat/moov suffix; corrupted prefix at most 1 MiB |
| Orphan track recovery | Valid original sample tables, self-contained data references and at least one video track |
| Interleaved AVC recovery | Surviving audio index, independent stco/stss, complete non-overlapping media coverage, four-byte NAL lengths, one I/P slice per picture and matching IDR positions |
| Reference-based repair | Compatible healthy recording; constrained H.264 fallback where applicable |

Inline SPS/PPS are preferred for AVC reconstruction; compatible reference decoder parameters may be used when both are missing. Original timestamps and movie edit lists may be lost; constant frame rate can be estimated from audio duration. Audio-only export, arbitrary HEVC reconstruction, encrypted media and unsupported fragmented layouts are not guaranteed or supported by these recovery paths. Missing or overwritten media cannot be recreated. Subtitles, data tracks and metadata may be omitted. Full decoding is not proof that all original content survived.

### Privacy and security

The source is opened read-only and copied into a private job directory. Exports use exclusive filenames. The app and helpers use macOS App Sandbox without network entitlements; FFmpeg networking is disabled and protocols are restricted to file/pipe. Upstream revisions are pinned and Untrunc crash-time shell/GDB spawning is removed. Diagnostics may contain local paths; redact before sharing. No user media is committed or used in CI. These measures are not a comprehensive security audit.

### Build from source

On Apple Silicon macOS with Xcode command line tools, git, pkg-config and Python 3:

```bash
bash scripts/build-engines.sh fetch
bash scripts/build-engines.sh build
bash scripts/package.sh
```

Network downloads occur in the explicit fetch phase. Packaging verifies signatures and runs self-tests before creating the DMG. [GitHub Actions](https://github.com/JohnsonGarden/VideoRepair-Offline/actions) publishes DMG and SHA256 artifacts after successful tests.

### License and contributions

The independent app is [MIT licensed](LICENSE). Untrunc is GPL-2.0; FFmpeg is built with GPL enabled. Distributed DMGs include upstream notices and corresponding source archives, including build scripts. See [engine build script](scripts/build-engines.sh) for pinned revisions. Report issues with redacted diagnostics and synthetic reproductions, not private recordings.

---

## 简体中文

VideoRepair Offline 是一款基于 SwiftUI 的 macOS 原生视频修复工具，面向无法播放、容器损坏或出现 `moov atom not found` 的 MP4 文件。结合 FFmpeg、Untrunc 和独立实现的 ISO BMFF / H.264 重建算法，修复过程完全在本地执行。

### 核心功能

- 自动修复：无损重新封装、跳过损坏包、深度容器抢救及可选参考视频修复。
- 只读二进制诊断：识别容器边界、残存索引、零字节比例和采样信息熵。
- 利用残存轨道索引重建电影元数据，保留原媒体偏移。
- 满足严格校验条件时，利用残存音频、视频分块和关键帧索引，无参考重建 H.264 视频。
- 导出前完整解码音视频，不覆盖原文件。
- 无账号、无遥测、无云端处理、无运行时依赖下载或自动更新。

### 真实案例验证 — v0.4.0

一个 567.69 MB、因电影元数据缺失而无法播放的 MP4，在没有参考视频的情况下成功恢复。重建了 22,310 帧 H.264 视频和 69,723 个音频样本，744 个 IDR 位置全部匹配残存关键帧索引。完整解码通过，用户确认音频及进度条拖动播放正常。估算时长约 24 分 47 秒。这是单个真实案例，并非通用成功率或逐字节恢复证明。

### 下载与使用

支持 Apple Silicon Mac、macOS 13 及以上版本；输入 MP4 最大 1 GiB。

1. 下载 [v0.4.0 CI 安装包](https://github.com/JohnsonGarden/VideoRepair-Offline/actions/runs/49818482783/artifacts/17010528065)（可能需要登录 GitHub）。
2. 解压 ZIP，打开 DMG，将应用拖入「应用程序」。
3. 选择损坏视频及本地非云同步输出目录。
4. 选择「自动」或「深度容器抢救」；仅在需要时添加同设备、同编码设置的正常参考视频。
5. 开始修复，导出后检查播放、时长、进度条定位及音画同步。

安装包采用临时签名（ad-hoc），未经 Apple 公证或 Developer ID 签名。Gatekeeper 可能阻止运行，建议优先自行验证并本地构建，不要全局关闭 Gatekeeper。请保留原文件及备份。

### 修复策略与边界

| 策略 | 适用条件 |
| --- | --- |
| 重新封装 / 跳过损坏包 | 容器可解析且存在有效媒体包 |
| 损坏前缀抢救 | 连续有效的 mdat/moov 后缀，损坏前缀不超过 1 MiB |
| 残存轨道重建 | 原始样本表有效、数据引用为本地自包含，至少一个视频轨道 |
| 交错 AVC 重建 | 音频索引及独立 stco/stss 幸存，媒体范围完整且不重叠，四字节 NAL 长度、每画面一个 I/P slice、IDR 位置一致 |
| 参考视频修复 | 编码设置匹配的正常录像；特定条件下支持 H.264 回退方案 |

AVC 重建优先使用码流内 SPS/PPS，两者均缺失时可尝试匹配参考视频的解码参数。原始时间戳和电影级编辑列表可能无法恢复，帧率可能根据音轨时长估算。暂不支持单独导出音频；不保证任意 HEVC 重建、加密媒体或不受支持的分片布局。被覆盖或丢失的媒体数据无法凭空恢复，字幕、数据轨及元数据可能丢失。完整解码不等于原内容全部恢复。

### 隐私与安全

原文件以只读方式打开并复制至私有工作目录，导出不覆盖已有文件。应用及辅助程序采用无网络权限的 macOS App Sandbox；FFmpeg 禁用网络，仅允许 file/pipe 协议。固定上游源码版本，移除 Untrunc 崩溃时调用 Shell/GDB 的逻辑。诊断日志可能包含本地路径，分享前请脱敏。真实用户视频不进入仓库或 CI。上述措施不代表已完成全面安全审计。

### 从源码构建

在 Apple Silicon Mac 安装 Xcode 命令行工具、git、pkg-config 和 Python 3：

```bash
bash scripts/build-engines.sh fetch
bash scripts/build-engines.sh build
bash scripts/package.sh
```

依赖下载集中在显式 fetch 阶段。打包脚本验证签名并执行自测，成功后生成 DMG。[GitHub Actions](https://github.com/JohnsonGarden/VideoRepair-Offline/actions) 在测试通过后提供 DMG 与 SHA256 校验文件。

### 开源许可与贡献

独立应用代码采用 [MIT 许可证](LICENSE)。Untrunc 采用 GPL-2.0，FFmpeg 启用 GPL 构建。DMG 包含上游许可声明及对应源码归档和构建脚本。固定版本见 [引擎构建脚本](scripts/build-engines.sh)。欢迎提交 Issue，建议使用脱敏日志和合成测试样本，不要上传私人视频。
