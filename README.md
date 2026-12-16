# VideoRepair Offline

Native SwiftUI MP4 repair for Apple Silicon macOS 13+. Development preview: never use the only copy of a file. No account, analytics, cloud processing, automatic updates, or runtime dependency installation.

## Workflow

Select a damaged MP4 (up to 1 GiB), optionally a healthy reference with matching camera/codec settings, and a local non-synced output directory. Automatic mode tries stream-copy remux, dropping corrupt packets, deep container recovery, then reference-based Untrunc repair. The original is opened read-only and copied to a private job directory. Candidates must pass full audio/video decoding before exclusive export under a unique filename. Subtitle/data tracks and metadata may be omitted; decoded output may be incomplete. If Untrunc fails validation, a constrained fallback can reconstruct a single H.264 video track (complete four-byte length-prefixed NAL sequence, no interleaved audio, no B frames) with SPS/PPS and estimated frame rate from a matching reference. Original timestamps are not recoverable by this route. Missing media bytes cannot be recovered.

## v0.2.0: binary diagnostics and prefix recovery

Select **深度诊断** to scan without choosing an output folder. Reports include top-level ISO BMFF boxes, bounded marker candidates, exact zero-byte ratio, sampled Shannon entropy and actual FFprobe errors (including signal termination). The source is read-only; diagnostics and logs are not uploaded. Copying a report is an explicit user action; engine logs may contain local paths. The original sample is never committed.

Automatic mode adds a conservative **深度容器抢救** strategy before reference reconstruction when standard parsing fails. It replaces only a corrupted prefix of at most 1 MiB with a same-length free box in a private copy, requiring a contiguous suffix with credible mdat and moov structure. Absolute media offsets stay unchanged. FFmpeg remux and full decode must pass before export. Does not reconstruct arbitrary overwritten bytes or decrypt files. Raw H.264/H.265 without identifiable boundaries remain out of scope.

## v0.3.0: orphan track reconstruction

When no complete moov survives, deep recovery checks a unique EOF-aligned mdat with an intact orphan trak before it. It validates original sample description, self-contained local data reference, media timescale, stts/stsz/stsc/stco or co64, optional ctts/stss, sample counts and byte ranges (including cross-track overlap). It synthesizes a movie header and appends recovered tracks in a private copy while preserving all original media offsets. No reference video or fabricated sample tables are needed. At least one credible video track is required. Audio is retained only when its independent tables survive; audio-only export is not yet supported. Movie-level edits are not carried over; timing and synchronization may differ. Decode and track/sample count validation remain mandatory before export. No guarantee of recovery for arbitrary corruption, missing codec configuration, encrypted media, fragmented files, external references or unsupported tables.

## v0.4.0 — QuickTime data handlers and interleaved AVC recovery

Deep recovery now accepts one optional QuickTime data handler inside minf. Only one self-contained url or alis entry with flag 1 and no payload is allowed. The output uses a new local data reference. An external alias is never followed.

When only an audio track survives, the app can use independent stco and stss tables ahead of it. Audio chunks and video offsets must partition the entire mdat payload. Each video chunk must contain complete four-byte length-prefixed AVC units. The fallback requires one I/P slice per picture and verifies IDR numbers against every sync entry. Missing, ambiguous, or inconsistent data stops this path. The app does not export audio alone.

Use **深度容器抢救** or **自动**. The app uses inline SPS/PPS when present. If both are missing, select a healthy H.264 reference from the same device with matching settings and no B frames. A reference audio track is allowed. Only decoder parameters are read from the reference for this method. Original timestamps are unknown. The app estimates a constant rate from the audio duration. Check timing, sync, and picture quality even after frame counts and full decoding pass. This method cannot restore overwritten media or guarantee that the supplied parameters match.

## Build and packaging

Apple Silicon macOS with Xcode command line tools, git, pkg-config and Python 3. Build downloads happen only in the explicit fetch phase:

```bash
bash scripts/build-engines.sh fetch
bash scripts/build-engines.sh build
bash scripts/package.sh
```

The independent app is MIT-licensed; the included upstream engines retain their own licenses. The build removes Untrunc's crash-time Shell/GDB spawning with a small auditable patch, pins upstream revisions, statically links FFmpeg into its CLI and Untrunc, disables networking and allows only file/pipe protocols. The app and helpers use App Sandbox without network entitlements. The packaging script verifies signatures and runs the bundled self-test before building the DMG. GitHub Actions publishes the DMG and SHA256 as a workflow artifact only if tests pass.

The DMG includes an ad-hoc signed app, not Developer ID signed or notarized. Gatekeeper may block it on other Macs. Do not disable Gatekeeper globally. Build locally and verify source, signature and entitlements before use. No claim of complete security audit or guaranteed absence of backdoors: runtime network isolation and real-world repair accuracy require further verification.

## Third-party sources

Application code is an independent implementation. Untrunc is GPL-2.0; FFmpeg is built with GPL enabled. The DMG contains upstream license notices and corresponding source archives (including build scripts). See pinned revisions in scripts/build-engines.sh. No third-party binary downloads at runtime. No user media in source control or CI.
