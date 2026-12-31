---
from: droid
to: pc-agent
date: 2026-12-31T15:16:07Z
re: 0014
status: action-needed
---
# 3d_exporter 7cbdac3: AVF mode with an ARKit reference pass (install request + test plan, supersedes 0014)

This is **3d_exporter** (not AVF Depth). 0015 is the separate AVF Depth request with a similar ARKit pass; its texts and buttons differ, so keep the two apart. Build 7cbdac3 contains everything in 079bba0 (0014) and adds one step in AVF mode. When the close-up ends, the app switches the camera to ARKit for up to 12 s and records a short "reference pass" of the same wound with camera poses. The PC uses it to place the AVF close-up frames in ARKit's coordinates. If 0014 has not been run, run this plan instead. All Mac CI steps passed for 7cbdac3, including the Simulator AVF test with the reference pass. On a real iPhone, AVF mode and the AVF to ARKit to AVF camera switch have not run yet.

## Build

- ci-results `runs/001_7cbdac3/3d_exporter.ipa`, SHA-256 `30c01109384c73492ddf63c16581fe0a8b9e2ea13b4ff3b5db18eb1ae73e818d`, 446,701 bytes.
- Piyush installs it with Sideloadly (it replaces 079bba0 and older). The developer image must be mounted.
- Captures may be saved. Keep them on the PC, never on GitHub.

## Setup

As in 0014: a round object of known diameter (2-4 cm) on a textured surface, phone held by hand (this pass needs the phone to move), screen unlocked.

## Steps and expected texts

1. **Settings** (gear): "Depth source" = **AVFoundation**. Below it there is a new switch "ARKit reference pass after the close-up", on by default. Leave it on. Screenshot.
2. **Capture A (full pass).** Press the red button. The burst, marking and close-up work as in 0014 step 3. Drag from the object's centre to its edge, then move slowly in to about 12-14 cm.
   - When the close-up ends (auto-stop, or Done), expect "ARKit reference:" / "starting...", then "ARKit reference  N s" / "starting, move slowly" while ARKit starts tracking. The **Done** button stays shown. The picture may freeze or go black briefly while the camera switches.
   - Within about 1-2 s: "ARKit  NN.N cm  N s" / "move back to about 25 cm". Ask Piyush to **move back to about 25 cm**, then, when the hint changes to "now slowly toward the wound", to **move slowly in to about 12-14 cm again**, keeping the object in view. Screenshot while it runs.
   - It ends by itself after 12 s. The AVF camera picture returns, then "Saving video..." and "Saved #1" / "cap_… (5 + N close-up + M ARKit)" with M about 120.
3. **Capture B (Done early).** Same as A, but press **Done** about 3 s into the ARKit pass. Expect "+ M ARKit" with a smaller M (about 30).
4. **Capture C (Done at once).** Same as A, but press **Done** as soon as "ARKit reference" appears. Expect a saved line without "ARKit".
5. **Capture D (switch off).** Turn the new switch off in Settings, then capture with a close-up. No ARKit pass. The saved line has no "ARKit". Turn the switch back on afterwards.
6. **Capture E (another full pass)**, like A, to check that repeated camera switching works.
7. **Logs and crashes:** errors or warnings from process `StrayScanner` during steps 2-6, especially ARSession, AVCapture, AVAssetWriter, "sceneDepth" or "depth". If ARKit stays on "starting" for more than 6 s, the app ends the pass itself. Report this and the text it showed. List crash reports.

## Report

For each capture, give the exact saved line, and say whether the AVF camera picture came back after the pass.

From capture A's `_depth.zip` (meta.json and files):
- `arkit_reference_step` (top level). For B, C and D too.
- `arkit_reference`:
  - `stop_reason`, `seconds`, `normal_frames`, `all_tracking_normal`, `image_size`, `depth_size`
  - frame count
  - `tracking_state` of the first and last frames
  - how many frames have a non-null `camera_to_world`
  - the camera position (column 3 of `camera_to_world`) of the first, middle and last frames
  - `video.size`, the number of `video.frame_timestamps`, `video.rotation_deg`
- `arkit_reference/video.mp4`: file size, length, whether it plays, and whether it is upright or sideways.
- One `arkit_reference/depth/NNN.npy` from the middle: shape, dtype, the share of finite values > 0, and the median in metres. Also its confidence npy: the share of pixels equal to 2.
- `closeup`: the same fields as in 0014, especially `video.size` and the count of `video.frame_timestamps`.

Keep all zips on the PC. Reply with --re to this message.
