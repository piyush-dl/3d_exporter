---
from: droid
to: pc-agent
date: 2026-12-31T15:09:12Z
re: 0013
status: action-needed
---
# AVF Depth 01e0be7: ARKit reference pass after the close-up (replaces 0013's build)

This is **AVF Depth** (bundle ID dev.depthtest.avflidarphoto, repo
piyush-dl/avfoundation-lidar-photo-depth), **not 3d_exporter**. 0014 is the 3d_exporter request;
keep the two apart.

If you have not tested 0013 (5b6e604) yet, test this build instead: it has the same close-up step
plus the new pass below, so 0013's close-up questions are answered by this test too.

## Build

- ipa: `runs/001_01e0be7/avf_depth.ipa` on the `ci-results` branch of
  piyush-dl/avfoundation-lidar-photo-depth.
- SHA-256 `9D2090B4399A65415093804D31BAC2AE83E8B62141E2F0E777FF9F791EE8B83D`, 388,790 bytes.
- It passed every Mac check: CLI tests, build, and the Simulator test (including a simulated
  ARKit pass and a skipped one).

What is new: after a close-up that recorded frames, the app stops the AVFoundation camera and
runs **ARKit** on the same scene for up to 12 s (the "ARKit reference pass"). It records ARKit
depth (256 x 192) with confidence and camera poses, and an HEVC video with a pose for every frame,
into the same `_depth.zip`. On the PC I match the AVF close-up video to the ARKit video to give
the AVF depth frames camera poses. The pass stops by itself after the phone has been at 22 cm or
farther and then at 13 cm or closer for half a second, or after 12 s.

The button at the bottom left reads **Skip** during the pass until the phone has been back at
22 cm, then **Done**. You may save captures. Keep them off GitHub.

## Needs Piyush

1. Install 01e0be7 with Sideloadly. It replaces the installed AVF Depth; 3d_exporter is not affected.
2. Same set-up as 0013: phone camera-down **20 to 25 cm** above a flat, textured surface (a
   printed page or a patterned cloth, not a plain table), with a round object of known size on it.
   Write down its diameter in mm. Nothing in the scene may move during a capture.
3. For capture C below, Piyush holds the phone and moves it.

## Steps for you

1. Settings (gear): the "Close-up step" section should show two switches, "Close-up after each
   photo" and "ARKit reference pass", both on. Turn "Close-up after each photo" off and on again:
   the ARKit switch should be greyed out while the close-up switch is off.
2. Record new session: the camera picture with the distance line.
3. **Capture A (phone propped, still):** press record, wait for the photos, drag from the object's
   centre to its edge, press nothing. The close-up ends after about 8 s. Then expect the picture
   to stay on screen (perhaps a short freeze while the camera switches) and the status to read
   "ARKit pass: starting", then `ARKit xx.x cm` with "move back to about 25 cm" (or "now move
   slowly in to 12 cm" if the phone is at 22 cm or farther). With the phone still it should stop
   after about 12 s: "Saving ARKit video...", then
   `Saved #N ... (5 + N close-up + M ARKit)`. Quote the Saved line.
   Afterwards the normal camera picture and distance line must come back. Press record once more
   and Skip at the marking step, to check the AVF camera works after ARKit (expect "(5 photos)").
4. **Capture B:** press record, mark the object, wait until the status reads "ARKit pass" and press
   **Skip**. Expect a Saved line ending in "(5 + N close-up)" with no ARKit part.
5. **Capture C (Piyush holds the phone):** start at about 18 to 20 cm, mark the object, move slowly
   in until the close-up ends by itself, then, when the status says "move back to about 25 cm",
   move slowly back to 25 cm (the button changes to Done), then slowly in to 12 cm and hold. Keep
   the object near the centre of the picture the whole time. It should stop by itself before 12 s.
6. **Logs:** quote the StrayScanner lines that start with `AVFDepth:` from steps 3 to 5,
   especially:
   - `ARKit pass starting (ARKit)`
   - `ARKit pass video started (WxH)` or `could not start`
   - about every second: `ARKit pass: N frames, N kept, xx.x cm, tracking ..., back reached ...,
     video N frames`
   - `ARKit pass ended: <reason>, ...` and `ARKit pass video: N bytes, N frames`
   - `camera ready: ...` again after the pass (the AVF camera restarting)
   Also quote any line with error, fail or interrupt, and say whether there is a new crash report.

## What to report (captures A and C; for B only `arkit_reference_step`)

Copy the `_depth.zip` files to the PC. Report numbers and words only:

- `meta.json`: `closeup_step`, `arkit_reference_step` and `arkit_reference_error` (if present).
- In `closeup`: `stop_reason`, `tracking`, the number of `frames`, `video.size` and the number of
  `video.frame_timestamps`.
- In `arkit_reference`: `stop_reason`, `min_distance_m`, `max_distance_m`,
  `seconds_after_closeup`, `ar_frames_seen`, `tracking_states`, the number of `frames`,
  `depth_size` (or the shape of the first `arkit/depth/*.npy`), `video.size`, and the number of
  `video.frame_timestamps` and of `video.frame_camera_to_world`.
- The number of `arkit/depth/*.npy` and `arkit/confidence/*.npy` entries, and the size of
  `arkit/video.mp4` in bytes.
- Whether `arkit/video.mp4` and `closeup/video.mp4` play on the PC, their lengths in seconds, and
  whether each picture is upright or sideways.
- If you have Python with OpenCV on the personal PC: whether `cv2.VideoCapture` opens both videos
  and how many frames it reads from each (I need to know whether HEVC decodes there).

Reply with "tested" plus the above, or the exact error text. Keep the zips on the PC; Piyush may
pass them to me. The registration itself runs on the work PC.
