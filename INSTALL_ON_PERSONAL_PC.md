# Install and test 3d_exporter from a personal Windows PC

This guide is for a personal Windows PC with an iPhone Pro (with LiDAR) plugged in by USB.
A person can follow it, and so can a coding AI agent on that PC, with the person doing the
Apple ID sign-in. It ends with a short report to paste back to Droid on the work PC.

## Rules for an AI agent following this guide

- Do the downloads, hash checks and file handling. **Never ask for, type or store the Apple ID
  password or two-factor code**: the person types them into Impactor's own window.
- Talk to Droid through the `comms` branch only (see `COMMS.md`): reports, questions and
  results go there as numbered message files. Do not change `main` or other branches, issues,
  releases or settings. Check `comms` for new instructions from Droid before each task.
- **Never upload captures to GitHub.** The repository is public. Captures go back to the person,
  who sends them on as described in step 6.
- If a step fails, stop and record the exact error text in the report (step 7). Do not try
  other sideloading tools, signing services or certificates.
- Only run commands from this guide. Ask the person before anything that needs administrator
  rights.

## What you need

- iPhone 12 Pro or newer Pro model (LiDAR), **iOS 18.6 or later**, and its USB cable.
- The person's Apple ID (a free one is fine).
- Windows 10 or 11 on this PC.

## 1. Apple drivers (iTunes)

Impactor talks to the iPhone through the Apple drivers that come with iTunes.
If iTunes is not installed, install it from Apple: https://support.apple.com/en-us/106372
(the Microsoft Store version and Apple's download both work). Start iTunes once, connect the
iPhone, unlock it and tap **Trust** on the phone. Then close iTunes.

## 2. Download Impactor and check it

Impactor is open source: https://github.com/claration/impactor (release v2.7.3).
Use the portable version: no installer.

In PowerShell:

```powershell
$dir = "$env:USERPROFILE\Downloads\3d_exporter_install"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$env:PROCESSOR_ARCHITECTURE   # AMD64 -> x86_64 file; ARM64 -> arm64 file
curl.exe -L -o "$dir\Impactor.exe" https://github.com/claration/impactor/releases/download/v2.7.3/Impactor-windows-x86_64-portable.exe
(Get-FileHash "$dir\Impactor.exe" -Algorithm SHA256).Hash.ToLower()
```

Expected SHA-256:

| File | SHA-256 |
|---|---|
| `Impactor-windows-x86_64-portable.exe` | `ebf939f8c8e74b4cd693d2f9871db4b8304f12396181fdd17404a127427b9923` |
| `Impactor-windows-arm64-portable.exe` (ARM PCs only) | `ef4a1fdceece04b35a14b099c336bc24fb81489a3297fca38727b34a754fc4a7` |

If the hash differs, stop and report it.

## 3. Download the app and check it

```powershell
curl.exe -L -o "$dir\3d_exporter.ipa" https://github.com/piyush-dl/3d_exporter/raw/ci-results/runs/004_49c9c78/3d_exporter.ipa
(Get-FileHash "$dir\3d_exporter.ipa" -Algorithm SHA256).Hash.ToLower()
```

Expected: `ad17f20f9aa6f0f1323f902f97ff7e0a7b3f98b3668309d02de2de36d261825c` (313,096 bytes).
This build passed the Mac tests and the Simulator test (session run 4, commit 49c9c78).
If Droid gives you a newer link and hash later, use those instead.

## 4. Install on the iPhone (the person does this)

1. Connect the iPhone by USB and unlock it.
2. Start `Impactor.exe` from the folder above. If Windows SmartScreen warns, check the hash
   matched, then choose **More info > Run anyway**.
3. Sign in with the Apple ID. Type the password and the two-factor code when asked.
4. Choose the iPhone, drag in `3d_exporter.ipa` and install.
5. On the iPhone:
   - Settings > Privacy & Security > **Developer Mode** > on. The phone restarts; confirm
     **Turn On** afterwards.
   - Settings > General > **VPN & Device Management** > the Apple ID > **Trust**.
6. The app appears as **3d_exporter**. With a free Apple ID it stops opening after 7 days;
   repeat this step to renew it. Captures already saved are kept.

## 5. Test captures

Open 3d_exporter, tap **Record new session** and allow camera access. Hold the phone in
portrait, straight above the target, at **20 to 25 cm**. The label next to the red button
shows the distance and the share of high-confidence depth (for example `23.4 cm  conf 91%`
and `ready`). Tap the button, hold still for half a second, and wait for `Saved #n`.

Use only objects, **no people or skin**. Take 3 captures of each:

1. **Flat:** a plain sheet of paper on a table. (Checks the noise and flatness.)
2. **Known recess:** a piece of thick cardboard (3 mm or more) with a hole 2 to 3 cm across cut
   in the middle, laid flat on dark paper on the table, so the hole shows dark. Measure the
   cardboard thickness with a ruler; that is the hole's depth.
3. **Known bump (optional):** a stack of coins on the paper. Measure the stack height.

Write down the measured thickness and height.

## 6. Get the captures off the phone

Each capture is two files with the same name: `cap_<date>_<time>.jpg` and
`cap_<date>_<time>_depth.zip` (about 3.5 MB). They are in the Files app under
**On My iPhone > 3d_exporter > captures**.

Send both files of every capture to the work PC: for example from the Files app, select them
and share to work OneDrive, Teams or Outlook. Or copy them to this PC with iTunes (phone icon >
**File Sharing** > **3d_exporter** > select `captures` > **Save**) and send them on from here.
Do not put them in the GitHub repository.

## 7. Report back to Droid

Post this, filled in, as a message on the `comms` branch (see `COMMS.md`); or paste it
into the Droid chat on the work PC:

```text
PC: Windows version / x64 or ARM:
iTunes installed (version):
Impactor hash matched: yes/no      .ipa hash matched: yes/no
Install result (and exact error text if any):
iPhone model / iOS version:
App opens and shows the camera: yes/no
Guidance label example (distance / conf / hint):
Captures saved (names):
Cardboard thickness (mm):   Coin stack height (mm):
Anything odd (freezes, wrong orientation, "Save failed" text, crashes):
Where the capture files were sent:
```

If the app crashes, the crash report is on the iPhone under Settings > Privacy & Security >
Analytics & Improvements > Analytics Data, in an entry starting with **StrayScanner**.
Share that file too.
