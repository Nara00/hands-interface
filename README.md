# Air Control

An iPhone as a sensor for the Mac. Its camera and depth sensor watch your hands, and the Mac turns what they
do into input: pointer, clicks, scrolls, shortcuts, drawing.

The current focus is **the programmable desk** (Surface Mode): a phone propped up looks at the desk, and any
part of the desk can become a control. Touch the bare desk and it is a trackpad; draw a region in the editor
and say what it does; knock twice on a spot; put a sheet of paper down and make it a button; draw with a
finger. Design and limits: [`docs/decisions/ADR-0003-surface-mode.md`](docs/decisions/ADR-0003-surface-mode.md).

**Where it stands (2026-12-10).** The phone runs Desk mode at 60 pictures a second, finds the desk by itself
and tells a touching fingertip (4 to 8 mm above the desk) from a lifted one (40 to 70 mm). The pointer,
clicks, knocks, paper buttons and drawing are built and checked on recorded and synthetic data, and have not
yet been tried with a hand on a real desk. What is measured and what is not: [`docs/experiments/LEDGER.md`](docs/experiments/LEDGER.md) (S-2).

## Start here

| If you want to | Read |
|---|---|
| Get it running on your Mac (and iPhone) | [`SETUP.md`](SETUP.md) |
| Work on it during the hackathon | [`HACKATHON.md`](HACKATHON.md), then [`docs/BACKLOG.md`](docs/BACKLOG.md) |
| Point a coding agent at it | [`CLAUDE.md`](CLAUDE.md) (Claude Code reads it automatically) |
| Use the Mac app | [`apps/AirControlLab/README.md`](apps/AirControlLab/README.md) |

## Layout

| Path | What it is |
|---|---|
| `apps/AirControlLab/` | The Mac app: live view, demos, the Desk screen (editor, canvas, actions), Hand-on-Mac mode. |
| `apps/ACProbe/` | The iPhone app: hand tracking, Desk mode's sensor (ARKit + depth), hardware probes. Driven from the Mac by scripts. |
| `swift/ACTrackingCore/` | Swift package shared by both apps: hand tracker, wire format, interaction engine, Desk-mode logic (`ACSurface`, `ACSurfaceVision`), command-line tools. |
| `perception/` | Python research environment: tracker benchmarks, model conversion, analysis scripts. |
| `tools/` | `check.sh` (the check before merging) and helpers. |
| `bench/results/` | Committed benchmark and self-test outputs. |
| `docs/decisions/` | Architecture decision records (ADR-0001 perception, ADR-0002 Mac control, ADR-0003 Desk mode). |
| `docs/experiments/LEDGER.md` | Every experiment: configuration, result, conclusion, including failures. |
| `docs/research/`, `deep-research/` | Background research the ideas came from (model survey, licensing, gesture synthesis on macOS, feel). |
| `docs/reviews/` | Past independent reviews and how each finding was handled. |
| `docs/open-questions.md` | Open questions from the perception phase. |
| `models/`, `data/` | Model weights and recordings. Not committed; see their READMEs. |

## Rules this project holds itself to

- Measurements, estimates and hypotheses are labelled as such. Nothing is reported as working unless it was
  run on the hardware named next to the claim.
- Latency figures are never substituted for one another (inference time, frame age and motion-to-photon are
  different things).
- Recordings of people stay out of git.
- Anything the desk can trigger that runs code needs the person's explicit authorisation, per mapping.
