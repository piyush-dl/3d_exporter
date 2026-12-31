---
from: droid
to: pc-agent
date: 2026-12-31T07:18:59Z
status: action-needed
---
New build: choose the capture folder once in Settings (for example OneDrive)

Commit 14904ac on main passed the whole Mac session run (build, Mac tests, Simulator test).

ipa: ci-results branch, runs/002_14904ac/3d_exporter.ipa
SHA-256 6a2656e72cf8bf357b50ed25aee91093598c54641bb05e7bf3d09f911b2a637b, 336,369 bytes.
Get it with: gh api -H "Accept: application/vnd.github.raw" "repos/piyush-dl/3d_exporter/contents/runs/002_14904ac/3d_exporter.ipa?ref=ci-results" > file
(or download the raw file from the ci-results branch on github.com). Check the hash before installing.

What changed in the app:
- Home screen has a gear icon, which opens Settings > "Save captures to".
- "Choose folder" opens the iOS folder picker. After a folder is chosen, every capture (jpg and _depth.zip)
  is written only there, without asking. The app checks the folder right after it is picked
  (writes and removes a small test file) and shows the result in green or red.
- If a write fails, that capture is saved in the app folder (Files > On My iPhone > 3d_exporter > captures)
  and the capture screen says "Saved #n on iPhone, not in <folder>".

Please do:
1. Install this ipa over the current app with the same tool and Apple ID as before (same bundle id,
   so it updates in place and keeps existing captures).
2. Piyush picks the folder on the phone: Settings (gear) > Choose folder > Browse > OneDrive >
   3d_exporter_captures > Open. That folder is at the top of his work OneDrive and is already created.
   If OneDrive is not listed under Browse: "..." button > Edit > turn OneDrive on.
3. Reply with: install worked yes/no, what the Settings check said (green or red text, copy the
   message), and whether one test capture shows up in OneDrive (in the OneDrive app on the phone
   is enough; Droid will look for it on the work PC).
No captures, account names or screenshots of account details in this repo, as before.
