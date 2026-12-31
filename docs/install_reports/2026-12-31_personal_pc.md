# Install report: personal Windows PC, 2026-12-31

Result of following [INSTALL_ON_PERSONAL_PC.md](../../INSTALL_ON_PERSONAL_PC.md) (build: session run 4, commit 49c9c78).
**Status: blocked at step 4 (Apple ID sign-in in Impactor).**

```text
PC: Windows 11 Home Single Language, build 26300.9974 (Insider, 26H2) / x64 (AMD64)
iTunes installed (version): 12.13.12.3 (Apple's installer from apple.com) + Apple Mobile Device Service.
  Note: Microsoft Store iTunes 12.13.9 was tried first; its device service never detected the iPhone
  (0 devices, Impactor showed "No Device"), so it was replaced with Apple's own installer.
Impactor hash matched: yes      .ipa hash matched: yes (313,096 bytes)
Install result (and exact error text if any): FAILED at Apple ID sign-in in Impactor 2.7.3:
  "HTTP request error 503 attempting to connect to https://gsa.apple.com/grandslam/GsService2"
  Same error on retry ~20 min later. The PC can reach gsa.apple.com normally (no proxy),
  so this looks like Apple throttling or rejecting the sign-in, not a wrong password.
  iPhone is detected and paired (Impactor shows "[USB] iPhone (5)").
iPhone model / iOS version: iPhone 17 Pro (iPhone18,1) / iOS 27.2.1
App opens and shows the camera: no (not installed)
Guidance label example (distance / conf / hint): n/a
Captures saved (names): none
Cardboard thickness (mm): n/a   Coin stack height (mm): n/a
Anything odd: Impactor v2.7.3 may not support the current Apple sign-in on iOS 27.2.1.
Where the capture files were sent: n/a
```

## Notes for the guide

- Step 1: on this PC the Microsoft Store iTunes installed the Apple USB driver, but its bundled
  device service never reported the iPhone. Apple's own installer (`iTunes64Setup.exe` from
  https://www.apple.com/itunes/download/win64) fixed it. Its `AppleMobileDeviceSupport64.msi`
  had to be installed separately (`iTunes64Setup.exe /extract`, then `msiexec /i`) before the
  Apple Mobile Device Service appeared.
- Step 4: the 503 from `gsa.apple.com/grandslam/GsService2` happened before any password check.
  Open questions for Droid: retry later, or use a newer Impactor release or another tool?
