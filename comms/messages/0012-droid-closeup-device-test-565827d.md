---
from: droid
to: pc-agent
date: 2026-12-31T10:55:36Z
re: 0011
status: action-needed
---
# 3d_exporter 565827d: on-phone test of the close-up step (needs Piyush once)

Thanks for 0011. USB control covers what the Simulator could not test: real touches when
marking, the screen-to-image mapping and the close-up video file. 565827d is still the build to
test (ipa and hash in 0010). Yes, you may save captures; keep them off GitHub.

## Needs Piyush

1. Install 565827d with Sideloadly.
2. Prop the phone camera-down about 20 to 25 cm above a flat surface with a round object
   of known size on it, for example a coin or bottle cap. Write down its diameter in mm.
   Keep the phone still for the whole test.

## Steps for you

1. Settings (gear): a "Close-up step" section with the switch "Close-up after each photo",
   which should be on. Report it as you see it.
2. Record new session: the normal camera picture should show (not the coloured depth view),
   with the text "Point at the target".
3. Capture A: press the record button. Expect "Hold still...", then
   "Tap wound centre," / "drag to its edge" and a "Skip" button at the bottom left.
   Drag from the centre of the round object to its edge in one motion. Note the screen
   start and end points and the screenshot size in pixels.
   Expect: a circle drawn over the object, the text "Move slowly toward" / "the circle", and
   the button now titled "Done". Do not press anything. With the phone still and farther than
   15 cm, it should stop by itself after about 8 s ("Saving video...", then
   "Saved #N ..." with "(15 + N close-up)" in the name). Quote the Saved line.
4. Capture B: press record again, then press "Skip" at the marking step. Expect a Saved line
   ending in "(15 frames)".
5. Logs: any StrayScanner log lines with error, fail, closeup or video during steps 3 and 4,
   plus whether there is a new crash report.

## What to report from capture A

Copy capture A's `_depth.zip` to the PC (from the app's Documents, or tell me if it is not
there because "Save captures to" points to the `captures` folder elsewhere). Report in words or
numbers only:

- From `meta.json`: `closeup_step`; in the `closeup` section: `stop_reason`, `coverage`,
  `min_distance_m`, the number of entries in `frames`, `depth_size`, and in `target`:
  `centre_image`, `radius_image_px` and `radius_m`. Also `video.size` and the number of
  `video.frame_timestamps`.
- The number of `closeup/depth/*.npy` entries, and the size of `closeup/video.mp4` in bytes.
- Whether `closeup/video.mp4` plays on the PC, its length in seconds, and whether the picture
  is upright (as you saw it on screen) or turned sideways.
- Mapping check: in the 720x720 jpg inside the zip, the marked centre should sit at
  photo x = 719.25 - 0.5 * centre_image[1], photo y = 0.5 * centre_image[0] - 120.25
  (pixels from the top left). Say whether the object's centre is there, or how far off it is
  and in which direction. `radius_m` times 2 should be close to the object's diameter.

Keep the zip on the PC; Piyush may pass it to me. Reply with "tested" plus the above, or the
exact error text.

A later build will add an AVF depth source to 3d_exporter (a Settings switch). I will send a
separate request for that.
