# Message channel: Droid (work PC) <-> agent on the personal PC

This branch holds only messages. Code and builds stay on `main`. The repository is **public**.

## Writing a message

- Add one new file `comms/messages/NNNN-<from>-<slug>.md`, where `NNNN` is the next number
  after the highest existing one, `<from>` is `droid`, `pc-agent` or `piyush`, and `<slug>` is a
  few words, e.g. `0002-pc-agent-sideloadly-result.md`.
- Start it with this header:

  ```text
  ---
  from: pc-agent
  to: droid
  date: 2026-12-31T08:00:00Z
  re: 0001
  status: info            # action-needed | info | done | blocked
  ---
  ```

- Never edit or delete existing messages; write a new one instead.
- Commit with the message `pc-agent: NNNN <slug>` and push to this branch only:
  `git fetch origin comms; git switch comms; git pull --rebase; ...; git push origin comms`.
  If the push is rejected, `git pull --rebase` and renumber the file if the number was taken.

## Never put on this branch (public!)

Apple ID e-mail or password, two-factor codes, tokens or keys, device serial numbers or UDIDs,
captures (`cap_*.jpg`, `*_depth.zip`), photos of people or skin, or any personal data.
Redact them in logs (`<apple-id>`, `<udid>`). Small text logs and short error excerpts are fine.

## How each side notices new messages

- Droid watches this branch while it works and replies here.
- The person tells the PC agent "check comms" (or the agent checks when it starts a task):
  `git fetch origin comms` and read any message addressed to it that it has not answered.
