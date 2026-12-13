# Hackathon rules

Two people, two coding agents, one repository, **five hours of coding. Nothing more.** Every rule below
exists to protect those hours. Read this once; it takes three minutes.

## The goal

A live demo of the **programmable desk**: a phone looks at the desk and the desk becomes an input device for
the Mac. What has to work on stage, in priority order:

1. A trackpad on the bare desk (pointer, tap to click).
2. Knocks that mean something by where they land.
3. Paper buttons and objects on the desk as controls.
4. Drawing on the desk with a finger, with colours.

The pending work is in [`docs/BACKLOG.md`](docs/BACKLOG.md). Take items from the top.

## Time

| From | To | What |
|---|---|---|
| 0:00 | 0:20 | Setup ([`SETUP.md`](SETUP.md)), `tools/check.sh` passes on both machines, each person picks a lane |
| 0:20 | 4:00 | Build. Merge to the shared branch at least every hour |
| 4:00 | — | **Feature freeze.** Only fixes from here |
| 4:00 | 4:30 | Integrate, run the demo end to end on the stage setup |
| 4:30 | 5:00 | Rehearse the demo twice. No code unless the demo is broken |

Time rules for people **and their agents**:

- **No external model reviews** (Codex, Astra, any second model asked to review). They take 25 to 40 minutes
  and tend to start a loop of fix, review, fix. Not during the hackathon. A teammate's eyes for two minutes
  are worth more.
- **No loops.** An agent that has tried the same thing three times, or has spent 15 minutes without a visible
  step forward, stops and tells its human. The human cuts scope or switches task.
- **No swarms.** No multi-agent workflows, no deep-research runs, no long background jobs. One agent per
  person, working in the foreground.
- **No refactors** of code you are not changing for a feature. Polish after the hackathon.
- **Size before starting.** If an item does not fit in about an hour, cut it down until it does or skip it.
- **The phone is shared hardware.** Only one person runs a phone session at a time; say so out loud.

## Lanes (who owns what)

Each person owns a lane. Editing a file in the other lane is fine for a one-line fix; anything bigger, ask
first.

| Lane | Owner | Files |
|---|---|---|
| **Sensing**: the phone, the geometry, touch detection, knocks, objects | Matías (has the phone set up) | `apps/ACProbe/`, `swift/ACTrackingCore/Sources/ACSurface/` (except `Actions.swift`, `Workspace.swift`), `ACSurfaceVision/`, `apps/AirControlLab/Sources/Surface/SurfaceHub.swift`, `DeskMicrophone.swift`, `HandSources/` |
| **Experience**: what the person sees and what the desk does | Teammate | `apps/AirControlLab/Sources/Surface/Editor/`, `Surface/Canvas/`, `Surface/ActionDispatcher.swift`, `Surface/SurfaceScreenView.swift`, `Surface/SurfaceModel.swift`, demo workspace, pitch, docs |

The Experience lane can be worked on entirely without a phone (`SETUP.md` §4).

**Shared files** (everyone touches them; keep each edit small and merge it quickly):
`apps/AirControlLab/project.yml`, `swift/ACTrackingCore/Package.swift`, `Sources/Core/AppModel.swift`,
`Sources/App/SelfTest.swift`, `Sources/Views/ContentView.swift`, `ACSurface/Actions.swift`,
`ACSurface/Workspace.swift` (the workspace file format), `docs/BACKLOG.md`.

## Branches

- **`perception-foundation`** is the shared branch (GitHub's default). It always builds and passes
  `tools/check.sh`. Nobody commits work-in-progress to it directly.
- Work on a short branch: **`<name>/<topic>`**, e.g. `matias/knock-zones`, `<name>/demo-workspace`. One topic,
  under an hour.
- To merge:
  ```sh
  git fetch && git rebase origin/perception-foundation
  tools/check.sh                                     # must print CHECK: PASS
  git switch perception-foundation && git pull --ff-only
  git merge --ff-only <name>/<topic> && git push
  ```
  If `--ff-only` refuses, someone merged first: rebase again and re-run the check.
- Never `git push --force` to `perception-foundation`. Never rewrite history someone else has pulled.
- Conflict in a shared file: keep both sides, rebuild, run the check. If it is not obvious in two minutes,
  ask the other person.

## Commits

- Small, one thing each, message says what changed and why.
- **Never commit `data/`** (recordings of people), screenshots or videos of people, model weights, or
  secrets. `.gitignore` covers the usual paths; look at `git status` before committing.
- Claim only what was tried: "works with a hand on the desk" only if a hand was on the desk. "Builds,
  untested on the phone" is a fine thing to write.
- Long experiment write-ups can wait until after the hackathon; if you measure a number, add one line to
  `docs/BACKLOG.md` under the item.

## When something breaks the shared branch

Whoever notices says so at once. The person whose merge broke it fixes it or reverts their own commit
(`git revert`, never a reset of the shared branch) within ten minutes.
