# VideoRepair Offline

Native SwiftUI MP4 repair for Apple Silicon macOS 13+. Development preview: never use the only copy of a file. No account, analytics, cloud processing, automatic updates, or runtime dependency installation.

## Workflow

Select a damaged MP4 (up to 1 GiB), optionally a healthy reference with matching camera/codec settings, and a local non-synced output directory. Automatic mode tries stream-copy remux, dropping corrupt packets, then reference-based Untrunc repair. The original is opened read-only and copied to a private job directory. Candidates must pass full audio/video decoding before exclusive export under a unique filename. Subtitle/data tracks and metadata may be omitted; decoded output may be incomplete. If Untrunc fails validation, a constrained fallback can reconstruct a single H.264 video track (complete four-byte length-prefixed NAL sequence, no interleaved audio, no B frames) with SPS/PPS and estimated frame rate from a matching reference. Original timestamps are not recoverable by this route. Missing media bytes cannot be recovered.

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
