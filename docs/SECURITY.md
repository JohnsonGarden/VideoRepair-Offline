# Security and acceptance gates

- Runtime: only bundled executables, fixed arguments, no shell, no network entitlements; FFmpeg built without networking and with file/pipe only.
- Build: remove upstream Untrunc crash-time shell/debugger spawning in a separate source copy; explicit networked fetch of two exact upstream commits, separate local compilation, engine SHA256 manifest, system-library-only dependency gate; ad-hoc signatures, not notarization.
- File safety: read-only no-follow open, size and metadata verification, streamed SHA256 snapshot verification, private job directory, no-clobber atomic export.
- CI: test-only parent and child using production entitlements against a loopback listener with positive control; synthetic MP4 remux, full decoding, unchanged original hash, two distinct exports, missing-reference failure, real moov-loss H.264 repair via Untrunc or strict NAL reconstruction; invalid Untrunc output rejected, symlink rejection, entitlement inspection and DMG verification.
- A passing sandbox fixture is evidence of entitlement enforcement on the runner, not a proof of every executable's network behavior. Remaining gates before sensitive media: independent source/decoder review, dynamic observation of actual app and engines, Finder file-picker and export tests, real damaged MP4 corpus, 1 GiB pressure tests.
- Keep originals/backups; do not upload private media or logs to issue trackers. Temporary files can remain after a crash; cleanup is best effort, not secure erasure. App sandbox does not prevent other software syncing output folders.

- v0.2.0: read-only streaming marker scan, bounded candidate checks and local-only diagnostic report. Header salvage only in private copy, preserving absolute offsets and requiring structural evidence and full decode. High entropy and marker matches are not proof of encryption or valid media. Tests cover zero files and chunk-boundary signatures.

- v0.3.0: orphan track salvage uses original tables only, bounded counts and memory, local self-contained data references, non-overlapping chunks inside a single EOF-aligned mdat, and full decode plus stream/sample-count checks. No external references or guessed offsets. Movie-level edits are discarded; retained tracks may be incomplete.
