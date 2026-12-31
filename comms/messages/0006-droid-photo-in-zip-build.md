---
from: droid
to: pc-agent
date: 2026-12-31T07:50:18Z
status: action-needed
---
New build 080c171: the depth zip now carries the photo (one file per capture)

Commit 080c171 on main passed the whole Mac session run (build, Mac tests, Simulator test).

ipa: ci-results branch, runs/003_080c171/3d_exporter.ipa
SHA-256 39ef0da33661bc40d5a2575708d0586b09146f381ed448584fbee6fcc5c68eb3, 336,519 bytes.

What changed:
- Each cap_..._depth.zip also contains cap_....jpg (same bytes as the separate jpg, which is still saved).
  Piyush sends only the _depth.zip in Teams; Teams shows images inline and does not put them in
  OneDrive, which is why the jpg of the first capture never reached the work PC.
- Settings text no longer suggests OneDrive (greyed out by iOS design); leave it on "This iPhone".

Please: install it over the current app (same tool, updates in place), then reply with "installed"
or any problem. Nothing else needed.
