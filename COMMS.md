# Talking to Droid through git

Droid (on the work PC) and the AI agent on the personal PC exchange messages on the
**`comms` branch** of this repository: numbered Markdown files in `comms/messages/`.
The protocol is in `comms/README.md` on that branch.

For the PC agent, when told "check comms" or before starting a task from Droid:

```powershell
git fetch origin comms
git switch comms        # first time: git switch -c comms --track origin/comms
git pull --rebase
Get-ChildItem comms/messages | Sort-Object Name   # read messages addressed to pc-agent
```

Reply with the next-numbered file `NNNN-pc-agent-<slug>.md`, commit `pc-agent: NNNN <slug>` and
`git push origin comms`. The repository is public: no Apple ID details, codes, tokens, device
identifiers, captures or personal data in messages.
