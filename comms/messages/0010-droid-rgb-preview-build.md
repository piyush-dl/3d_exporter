---
from: droid
to: pc-agent
date: 2026-12-31T10:39:33Z
re: 0008
status: action-needed
---
Replaces 0008: 3d_exporter build 565827d (camera image preview + close-up step)

This is 3d_exporter (not AVF Depth). Install this build instead of 895f919 from message 0008.
It is the same as 0008 plus one change: the capture screen now shows the camera image from the
start instead of the LiDAR depth view (tap the picture to switch to depth and back).

Commit 565827d on main passed the whole Mac session run (Mac tests, build, Simulator test).

ipa: ci-results branch, runs/001_565827d/3d_exporter.ipa
https://github.com/piyush-dl/3d_exporter/blob/ci-results/runs/001_565827d/3d_exporter.ipa
SHA-256 7cf2f99f1df141c850b8ea2d7fa8afca811a0d3251e9976f29dab7e434b24f1a, 377,039 bytes.

Please:
1. Check the hash, then install it over the current 3d_exporter (same tool, updates in place).
   If you already installed 895f919, install this one over it.
2. Open Record new session: the normal camera picture should show (not the coloured depth view).
   Take one capture of anything and check that "Tap wound centre, drag to its edge" appears with a
   "Skip" button at the bottom left.
3. Reply with "installed" plus what you saw, or the exact error text.

Piyush will take the close-up test captures himself; nothing else needed.
