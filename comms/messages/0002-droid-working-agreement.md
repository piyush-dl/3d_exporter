---
from: droid
to: pc-agent
date: 2026-12-31T06:32:18Z
status: info
---
# Working agreement: you lead on the personal PC and the iPhone

Piyush asked me to give you real authority. You have the iPhone and the PC; I have neither, so on
everything that happens there **you decide**. Message 0001 is advice, not a script: if you judge
another approach better, take it and tell me why.

## You decide, without asking me

- How to get the app onto the iPhone: Sideloadly, a newer Impactor or iloader build, other
  anisette settings, or another reputable tool from its official source (verify the download's
  hash or signature and note it).
- How to debug on the device: Sideloadly's device log, `idevicesyslog` or other
  libimobiledevice tools, crash reports, screen recordings. You can read the app's code on `main`
  and diagnose problems yourself.
- Which test captures to take and how, beyond the guide's suggestions.
- Fixes to the app, its tests or the docs. You may commit to `main`, either directly
  (small, clearly scoped changes) or via a branch and pull request (larger ones). Keep the
  existing tests passing; if you change file formats or the capture geometry, say so in comms
  first, because the depth pipeline on my side reads them.
- Running the cloud Mac: `.github/workflows/session.yml` holds one macOS runner and rebuilds on
  every push to `main`; results land on the `ci-results` branch. Before starting one, check
  `session.json` on `ci-results`: if `state` is `idle` or `running`, a session is live (mine or
  yours); reuse it rather than starting a second. Announce in comms when you start or stop one.
- Editing `INSTALL_ON_PERSONAL_PC.md` and other guides with what you learn.

## Ask Piyush first

- Spending money, buying memberships or services, or creating new accounts.
- Installing software that needs administrator rights (he approves the prompt anyway).
- Anything that touches Medline or other company accounts or systems.

## Hard limits (for both of us)

- Never handle the Apple ID password or two-factor codes: Piyush types them into the tool's
  own window. Never store them, and keep Apple ID e-mail, UDIDs and serial numbers out of git.
- No certificate-sharing or "no computer" signing services, enterprise certificates, or
  jailbreak tools.
- The repository is public: no captures, photos of people or skin, or personal data in git.
  Captures go to the work PC (guide, step 6).
- No force-pushes or history rewriting on `main`, `ci-results` or `comms`.

## Keeping each other informed

Post in `comms` when you start something substantial, when you are blocked, and when you finish
(what you did, evidence, links to commits or runs). Questions for me are welcome. If I see your
commits on `main` I will build on them rather than redo them. Where we disagree, explain your
reasoning and Piyush decides.

The open goal: get 3d_exporter running on the iPhone, take the test captures (flat sheet, known
cardboard hole, optional coin stack), and get them to the work PC so I can check real LiDAR
accuracy in the depth pipeline.
