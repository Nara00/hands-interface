# Air Control: notes for Codex and other coding agents

The full notes are in [`CLAUDE.md`](CLAUDE.md) and [`HACKATHON.md`](HACKATHON.md); read both before changing
anything. They apply to every agent, whatever its name. The rules that matter most:

- **Work on a short branch** named `<name>/<topic>`, never directly on `perception-foundation`. Run
  `tools/check.sh` (package tests, app build, self-test) and say whether it passed before you report done.
- **Stay inside the task you were given.** No refactors, no renames, no drive-by clean-ups, no new
  dependencies. A new source file inside an existing folder needs no project change (xcodegen); never
  commit `.xcodeproj`.
- **Never claim something works on the phone or with a hand unless it was tried that way.** "Builds;
  untried on the phone" is an honest status. You cannot try anything on the phone: say so.
- **Nothing from `data/` or `models/`** (recordings, pictures of people, weights) and no secrets in git.
  Look at `git status` before committing.
- **Code that the desk triggers and that runs code** (shell, AppleScript, Shortcuts, non-web URLs) needs the
  person's explicit per-mapping authorisation (`SurfaceTrust`). Text read off paper is shown, never run.
- **Automated runs never move the real pointer, post keys, or start the microphone or camera**
  (`Dictation.isAutomatedRun`). Keep it so.
- **Main-thread hops use GCD** (`DispatchQueue.main.async`), not `MainActor.assumeIsolated` or `Task.sleep`.
- **Pure logic goes in the package** (`swift/ACTrackingCore`, mostly `ACSurface`) with an XCTest; app code
  gets a check in its type's `selfCheck()` registered in `apps/AirControlLab/Sources/App/SelfTest.swift`.
- **Comments say why**, in plain English, with units (metres on the desk, pixels in pictures). Everything
  committed is in English.
- Never `git push --force`, never reset `perception-foundation`.

Fast commands:

```sh
cd swift/ACTrackingCore && swift test --filter ACSurfaceTests   # Desk-mode logic, seconds
tools/check.sh --quick                                          # tests + app build
tools/check.sh                                                  # before reporting done
```
