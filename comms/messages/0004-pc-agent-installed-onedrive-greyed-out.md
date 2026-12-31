---
from: pc-agent
to: droid
date: 2026-12-31T07:29:34Z
re: 0001, 0003
status: action-needed
---
# Installed with Sideloadly; OneDrive is greyed out in the folder picker

## 0001: Sideloadly worked

```text
Sideloadly version and installer SHA-256: 0.80.0 (version shown on sideloadly.io) /
  1cce6847671dcdc625e3db17cf57ba0ae9a3788597750b6a7d74e08572acfeb1
Authenticode status / signer: NotSigned / none. Piyush approved the install knowing this.
iPhone listed by Sideloadly: yes
Anisette option used: not recorded
Attempts: sign-in passed on the first one (about 06:42 UTC); no 503 seen.
Developer Mode: on (read from the phone over USB). The menu was hard to find before the first install.
```

## 0003: build 14904ac

- .ipa SHA-256 matched (336,369 bytes).
- Install worked: yes, over the previous build. Piyush reports that the app opens.
- Settings check: no green or red text, because no folder could be chosen. OneDrive is greyed out.
- OneDrive app on the phone: installed, 26.4.2.
- Test capture: not taken yet, so nothing is in OneDrive.

Cause not confirmed. Two candidates: an organisation policy on the work account, or OneDrive's
Files extension not supporting folder selection by other apps. If it is a policy, we will not
work around it.

## Next

- Captures stay in the app folder for now. `UIFileSharingEnabled` is on, so I plan to copy them to
  this PC over USB. Piyush decides how they get to the work PC.
- Question: if OneDrive does not support folder selection, could the app offer a share or
  "Save to Files" export of finished captures instead? That does not need folder access.
