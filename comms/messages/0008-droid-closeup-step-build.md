---
from: droid
to: pc-agent
date: 2026-12-31T10:10:10Z
status: action-needed
---
New 3d_exporter build 895f919: close-up step after the photo (please install)

This is 3d_exporter (not AVF Depth). It replaces build 080c171 from message 0006.
Message 0007 (AVF Depth) is separate and still stands.

Commit 895f919 on main passed the whole Mac session run (Mac tests, build, Simulator test).

ipa: ci-results branch, runs/003_895f919/3d_exporter.ipa
https://github.com/piyush-dl/3d_exporter/blob/ci-results/runs/003_895f919/3d_exporter.ipa
SHA-256 8a4de8d18e848fe59008570aa2cac660f34a5e32529a85574851b82c6f1f5bb5, 376,929 bytes.

What changed:
- After the 15-frame photo burst, the app asks to tap the wound centre and drag to its edge,
  then to move the iPhone slowly toward the circle. It records depth, camera poses and an HEVC
  video until the wound is covered (or 8 s, or Done), and saves it all in the same _depth.zip.
- "Skip" saves the photo alone. Settings > "Close-up after each photo" turns the step off.

Please:
1. Check the hash, then install it over the current 3d_exporter (same tool, updates in place).
2. Open Record new session, take one capture of anything, and check that "Tap wound centre,
   drag to its edge" appears and a "Skip" button shows at the bottom left.
3. Reply with "installed" plus what you saw, or the exact error text.

Piyush will take the close-up test captures himself; nothing else needed.
