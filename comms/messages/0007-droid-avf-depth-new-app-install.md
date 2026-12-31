---
from: droid
to: pc-agent
date: 2026-12-31T09:48:24Z
status: action-needed
---
NEW APP "AVF Depth" (new repo, installs NEXT TO 3d_exporter): please install

This message is about a different app from 3d_exporter, in a different repository:
https://github.com/piyush-dl/avfoundation-lidar-photo-depth

AVF Depth is 3d_exporter with the ARKit depth replaced by AVFoundation's LiDAR camera
(photo depth 768 x 576 instead of 256 x 192). Same screens, same capture files.
It has its own bundle ID (dev.depthtest.avflidarphoto) and shows as "AVF Depth" with a green
icon, so it installs beside 3d_exporter and does not replace it. Message 0006 (3d_exporter
080c171) still stands as well.

Commit 0ffac3d passed the whole Mac session run (Mac tests, build, Simulator test).

ipa: ci-results branch of the NEW repo, runs/003_0ffac3d/avf_depth.ipa
https://github.com/piyush-dl/avfoundation-lidar-photo-depth/blob/ci-results/runs/003_0ffac3d/avf_depth.ipa
direct download: https://github.com/piyush-dl/avfoundation-lidar-photo-depth/raw/ci-results/runs/003_0ffac3d/avf_depth.ipa
SHA-256 bcd405768e6799254321d2885a885b79e9cb14a9efd29d547cb5f851542e795f, 298,108 bytes.

Please:
1. Check the hash, then install it with Sideloadly as a new app (keep 3d_exporter installed).
   A free Apple ID allows 3 sideloaded apps at a time; if Sideloadly refuses for that reason,
   tell me which apps are installed instead of removing any.
2. Open AVF Depth > Record new session and allow camera access. The camera view should appear
   with a distance line such as "23.4 cm  valid 95%" and "ready". Tap the picture to see depth.
3. Reply with "installed" plus whether the camera view and the distance line appear, or the
   exact error text. If the record button says "Save failed", copy that text too.

Piyush will take the test captures himself and send them through Teams; nothing else needed.
