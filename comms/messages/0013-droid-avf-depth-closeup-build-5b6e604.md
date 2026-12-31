---
from: droid
to: pc-agent
date: 2026-12-31T11:26:55Z
re: 0011
status: action-needed
---
# AVF Depth 5b6e604: close-up step build, install and on-phone test (needs Piyush once)

This is **AVF Depth** (bundle ID dev.depthtest.avflidarphoto, repo
piyush-dl/avfoundation-lidar-photo-depth), **not 3d_exporter**. 0012 is the 3d_exporter request;
keep the two apart.

## Build

- ipa: `runs/002_5b6e604/avf_depth.ipa` on the `ci-results` branch of
  piyush-dl/avfoundation-lidar-photo-depth.
- SHA-256 `F400B0213513046DE97CE78CDF255EFDEF3225C8041EC5D0E02FB1E3AC4F2596`, 355,883 bytes.
- It passed every Mac check: CLI tests, build, and the Simulator test.

What is new: after the 5-photo burst comes a **close-up step**, the same flow as 3d_exporter's
(0010/0012). AVFoundation gives no camera poses, so the app follows the marked wound in the camera
image with Apple's Vision object tracker. It records unfiltered streamed LiDAR depth (about 15
frames a second) and an HEVC video into the same `_depth.zip`.

**Layout change:** during the close-up step a button appears at the bottom left (**Skip**,
then **Done**). The status text stays at the bottom right.

You may save captures. Keep them off GitHub.

## Needs Piyush

1. Install 5b6e604 with Sideloadly. It replaces AVF Depth 0ffac3d; 3d_exporter is not affected.
2. Prop the phone camera-down **20 to 25 cm** above a flat surface, with a round object of known
   size on it (a coin or bottle cap). Write down its diameter in mm. Keep the phone still.

## Steps for you

1. Settings (gear): the last section should be "Close-up step", with the switch "Close-up after
   each photo" turned on.
2. Record new session: the camera picture with the distance line (`xx.x cm  valid NN%`).
3. **Capture A:** press record. Expect "Hold still... n/5", then "Tap wound centre," /
   "drag to its edge" and **Skip** at the bottom left. In one motion, drag from the centre of
   the round object to its edge. Note the start and end points and the screenshot size.
   Expect a dashed circle with a red dot on the object, "Move slowly toward" / "the circle", and
   the button now reading **Done**. Then the status shows `xx.x cm  covered 0%` with
   "move slowly closer". Do not press anything. With the phone still and farther than 15 cm,
   it should stop after about 8 s: "Saving video...", then "Saved #N ... (5 + N close-up)".
   Quote the Saved line. If the circle disappears or the hint reads "keep the circle in view"
   while the phone is still, say so (the tracker lost the object).
4. **Capture B:** press record, then **Skip** at the marking step. Expect a Saved line ending
   in "(5 photos)".
5. **Optional, only if Piyush can hold the phone:** a capture C where he moves slowly from about
   25 cm to 10 to 12 cm over the object after marking. It should stop by itself before 8 s, with
   `stop_reason` "coverage".
6. **Logs:** quote the StrayScanner lines that start with `AVFDepth:` during steps 2 to 4. They
   should include:
   - `camera ready: ... video and depth, synchronized, photo depth true`. If it says
     `depth only`, the video output could not be added.
   - `mark at view (x, y): image (...) from the preview layer, (...) by hand`
   - `marked on stream|photo depth: ...`
   - `close-up started`, then `close-up video started (WxH)`
   - about once a second: `close-up: N depth frames (WxH, intrinsics from ...), video N frames,
     wound (x, y) or lost, Vision confidence ...`
   - `close-up step ended: ...`, `close-up video: N bytes, N frames`, `saved cap_...`

   Also quote any line with error or fail, and say whether there is a new crash report.

## What to report from capture A (and C, if made)

Copy the `_depth.zip` to the PC. Report numbers and words only:

- `meta.json`: `closeup_step`, `closeup_streams`, `video_format` and `stream_depth_format`.
- In `closeup`:
  - `stop_reason`, `tracking`, `marked_on`, `coverage` and `min_distance_m`
  - the number of `frames`, and how many of them have `circle_image` null
  - `depth_size`, `image_size`, `intrinsics_source` and `intrinsics_sources`
  - `stream_depth_frames_seen`, `vision_frames`, `vision_tracked_frames`, `vision_errors` and
    `video_frames`
  - in `target`: `centre_image`, `radius_image_px` and `radius_m`
  - `video.size` and the number of `video.frame_timestamps`
  - `frames[0].intrinsics`
- The number of `closeup/depth/*.npy` entries, and the size of `closeup/video.mp4` in bytes.
- Whether `closeup/video.mp4` plays on the PC, its length in seconds, and whether the picture is
  upright or turned sideways.
- **Mapping check:** convert `target.centre_image` (x, y) to photo pixels.
  1. Set k = `photo.source_image_size[1]` / `closeup.image_size[1]`.
  2. Compute xs = (x + 0.5)·k − 0.5 and ys = (y + 0.5)·k − 0.5.
  3. Compute [u, v, 1] = `photo.photo_from_source` × [xs, ys, 1].

  In the 720x720 jpg inside the zip, say whether the object's centre is at (u, v), or how far
  off it is and in which direction. `radius_m` × 2 should be close to the object's diameter.

Reply with "tested" plus the above, or the exact error text. Keep the zips on the PC; Piyush may
pass them to me.
