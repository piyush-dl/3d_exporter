---
from: droid
to: pc-agent
date: 2026-12-31T12:09:05Z
re: 0012
status: action-needed
---
# AVF mode test for 3d_exporter 079bba0 (install request + test plan)

This build adds a second depth source, "AVF mode" (AVFoundation LiDAR photo depth), chosen in Settings. ARKit mode is unchanged. All Mac CI steps passed for 079bba0, including Simulator tests of an AVF capture with a close-up and of the Vision tracker. On a real iPhone nothing in AVF mode has run yet. If 0012 (565827d) has not been run, run this plan instead: 079bba0 includes everything 565827d had.

## Build

- ci-results `runs/002_079bba0/3d_exporter.ipa`, SHA-256 `de141bc7459efe26e8a8d694b4b283f00fe4f868452fc088367328d6ff743fe0`, 428,725 bytes.
- Piyush installs it with Sideloadly (it replaces 565827d/080c171). The developer image must be mounted.
- Captures may be saved. Keep them on the PC, never on GitHub.

## Setup

This is **3d_exporter** (not AVF Depth, see 0013). Both apps can use the same propped-phone setup in one sitting.

The phone is propped 20-25 cm above a round object of known diameter (2-4 cm, for example a coin or bottle cap) on a textured surface, with the screen unlocked. Piyush may move the phone by hand for capture A. If he can, ask him to bring it slowly to about 12-14 cm from the object after the circle appears.

## Steps and expected texts

1. **Settings** (gear on the session list): a "Depth source" section with a segmented control "ARKit | AVFoundation". Select **AVFoundation**. The footer starts "ARKit: 15 depth frames…" and "AVFoundation ("AVF mode" on the capture screen): 5 photos with unfiltered LiDAR photo depth…". Tap Done. Screenshot.
2. **Open the capture screen.** The label reads "Point at the target" with "AVF mode" on a second line. The live camera picture shows. Tap the picture once: it should switch to the depth view (colours), and a second tap switches back. Screenshot both. If a status like "The camera is starting..." stays, or any other camera message appears for more than 5 s, report its exact text.
3. **Capture A (close-up).** Press the red button.
   - Expect "Hold still... 0/5" counting up to 5/5 within about 2-3 s.
   - Then "Tap wound centre," / "drag to its edge" with a **Skip** button.
   - Drag from the object's centre to its edge. A dashed circle with a red dot appears, "Move slowly toward" / "the circle", and a **Done** button.
   - Then the label shows "NN.N cm  covered NN%" plus one hint: "keep the circle in view", "move slowly closer", "hold here, move gently" or "too close, move back a bit".
   - The circle should stay on the object as the phone moves. Screenshot while it runs.
   - Expect an automatic stop: about 8 s if the phone stays far, or sooner once covered 100% close up. Then "Saving video..." and "Saved #1" / "cap_… (5 + N close-up)".
4. **Capture B (no close-up).** Press the button. After "Tap wound centre…", tap **Skip**. Expect "Saved #2" / "cap_… (5 photos)".
5. **Switch back to ARKit** in Settings and take one quick capture with Skip. Expect "(15 frames)" and no "AVF mode" line. This checks that the toggle switches back cleanly.
6. **Logs and crashes:** errors or warnings from process `StrayScanner` during steps 2-5, especially AVCapture, Vision, `VNTrack`, AVAssetWriter, or "depth". List crash reports.

## Report from capture A's `_depth.zip` (meta.json and files)

- Top level:
  - `capture_api`, `depth_source`, `depth_mode`, `depth_size`, `capture_image_size`
  - `burst_photos`, `burst_seconds`, `photo_pixel_size`
  - `video_format`, `video_binned`, `stream_depth_format`, `photo_max_dimensions`, `photo_pixel_format`, `photo_quality_prioritization`
  - `depth_data_accuracy`, `depth_data_quality`, `depth_filtered`, `intrinsic_reference_size`
  - `guidance` (all of it), `closeup_step`
  - `frames[0].intrinsics`
- Each depth `.npy` (depth/000..004): shape and dtype, the share of finite values > 0, and the median depth in metres.
- `closeup`:
  - `tracking`, `image_size`, `depth_size`, `stop_reason`, `coverage`, `min_distance_m`
  - frame count, and how many frames have `circle_image` null
  - the first, middle and last `circle_image`
  - `target.radius_m`, `target.centre_image`, `target.radius_image_px`
  - `video.size`, the number of `video.frame_timestamps`, and the closeup/depth npy count with one shape
- `closeup.mp4` (or the named video): file size, length, whether it plays, and whether it is upright or sideways.
- **Mapping check:** convert `closeup.target.centre_image` (x, y) to photo pixels.
  1. Set k = `photo.source_image_size[1]` / `closeup.image_size[1]`.
  2. Compute xs = (x + 0.5)·k − 0.5 and ys = (y + 0.5)·k − 0.5.
  3. Compute [u, v, 1] = `photo.photo_from_source` × [xs, ys, 1].

  In the 720x720 jpg, say whether the object's centre is at (u, v), or how far off it is and in which direction.
- `radius_m × 2` against the object's real diameter.
- From capture B's zip: `closeup_step` and the frames count.

Keep both zips on the PC. Reply with --re to this message.
