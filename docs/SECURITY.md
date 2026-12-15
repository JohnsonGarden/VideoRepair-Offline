# Security and acceptance gates

- Runtime: only bundled executables, fixed arguments, no shell, no network entitlements; FFmpeg built without networking and with file/pipe only.
- Build: explicit networked fetch of two exact upstream commits, separate local compilation, engine SHA256 manifest, system-library-only dependency gate; ad-hoc signatures, not notarization.
- File safety: read-only no-follow open, size and metadata verification, streamed SHA256 snapshot verification, private job directory, no-clobber atomic export.
- CI: synthetic MP4 remux, full decoding, unchanged original hash, two distinct exports, missing-reference failure, real moov-loss repair via Untrunc, symlink rejection, entitlement inspection and DMG verification.
- Remaining gates before handling highly sensitive files: independent source/decoder review, dynamic network-denial tests for parent and child on macOS, Finder file-picker and export tests, real damaged MP4 corpus, 1 GiB pressure tests. App sandbox is not a proof of no data leakage (e.g., locally synced folders).
- Keep originals/backups; do not upload private media or logs to issue trackers. Temporary files can remain after a crash; cleanup is best effort, not secure erasure.
