#!/usr/bin/env python3
"""Assemble a self-contained, sanitised package for an independent reviewer.

    python3 tools/make_review_package.py <output-dir> [--request docs/reviews/<request>.md]

Copies a whitelist of source, configuration, documentation and benchmark output into
<output-dir>, rewrites absolute paths to `<repo>` / `<home>`, and refuses to finish if the
local user name or the local git identity is still present anywhere in the package (other
e-mail addresses, e.g. public licensing contacts quoted in documents, are listed as a warning). Large binary
artefacts (videos, model weights, per-frame arrays) are left out and listed in MANIFEST.txt.

The package says what it was made from: MANIFEST.txt names the commit and its tree, and the tool refuses a
checkout whose tracked files differ from that commit (a review of a tree nobody can name again is a review
of nothing in particular; review 08, finding 21). Tracked files are read from the commit itself (the blobs
of its tree), not from the working files, so nothing edited between the check and the copy can get in
(review 09, finding 20); the request goes the same way and through the same checks. `--allow-dirty` makes
the package from the working files that differ and lists every one of them in the manifest. Included files
that are not in the commit at all (untracked or ignored: benchmark output, a response just saved) are listed
too, each with its SHA-256. PACKAGE.sha256 lists the SHA-256 of every file of the finished package, and the
tool prints the SHA-256 of that list: one line that names the package. A git command that fails stops the
tool.

WHICH tracked files go in is decided from the commit too (review 10, finding 21): the whitelist is matched
against the paths of the commit's own tree, so a tracked file missing from the working directory when the
tool runs is still packaged. The working directory is walked only for what the commit does not hold. The
tree named in the manifest is derived from the commit that was read, not asked for separately. The local git
identity is looked up with a distinction between "not configured" and "the command failed": the second
stops the tool (it would otherwise package without knowing what to look for).
"""

from __future__ import annotations

import argparse
import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
INCLUDE = [
    "README.md", ".gitignore", ".mcp.json",
    "docs/**/*.md", "docs/hardware/**/*.jsonl",
    "perception/pyproject.toml", "perception/src/**/*.py", "perception/scripts/*.py", "perception/tests/*.py",
    "perception/studies/**/*.py", "perception/studies/**/*.md",
    "perception/configs/*.yaml",
    "apps/ACProbe/Sources/*.swift", "apps/ACProbe/Sources/*.c", "apps/ACProbe/Sources/*.h", "apps/ACProbe/*.sh",
    "apps/ACProbe/project.yml",
    "apps/AirControlLab/Sources/**/*.swift", "apps/AirControlLab/Tools/**/*.swift", "apps/AirControlLab/project.yml",
    "apps/AirControlLab/*.sh", "apps/AirControlLab/*.md",
    "swift/*/Package.swift", "swift/*/Sources/**/*.swift", "swift/*/Tests/**/*.swift", "swift/*/Tests/**/Fixtures/index.json",
    "bench/results/*/*/SEGMENTS.md", "bench/results/*/*/segments.json", "bench/results/*/*/*/*/summary.json",
    "bench/results/*/*/INTERACTION*.txt", "bench/results/*/*/interaction/*.json", "bench/results/*/*/selftest/*.json",
    "bench/results/*/segments.json", "bench/results/*/REPORT.md", "bench/results/*/env.json", "bench/results/*/config.yaml",
    "bench/results/*/results.json", "bench/results/*/paced.json",
    "models/README.md", "models/coreml/manifest.json", "data/README.md", "data/public/manifest.json",
    "tools/*.py",
]
EXCLUDE_PARTS = {"__pycache__", ".venv", "build", "external", "smoke"}
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")


def git_identity() -> list[str]:
    """Values that must never leave the machine: read at run time, never stored in the repository."""
    vals = []
    for key in ("user.email", "user.name"):
        r = subprocess.run(["git", "config", "--get", key], capture_output=True, text=True, cwd=REPO)
        # 1: the key is not set (nothing to look for). Anything else that is not 0: the question was not answered.
        if r.returncode not in (0, 1):
            print(f"REFUSING: git config --get {key} failed ({r.returncode}): {r.stderr.strip()[:300]}")
            sys.exit(4)
        if r.stdout.strip():
            vals.append(r.stdout.strip())
    return vals


def pattern_regex(pattern: str) -> re.Pattern[str]:
    """A whitelist pattern as a regular expression over repository-relative paths: `**/` any number of
    directories (none included), `*` and `?` within one path component, as `Path.glob` reads them."""
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out += "(?:[^/]+/)*"
            i += 3
        elif pattern[i] == "*":
            out += "[^/]*"
            i += 1
        elif pattern[i] == "?":
            out += "[^/]"
            i += 1
        else:
            out += re.escape(pattern[i])
            i += 1
    return re.compile(out + r"\Z")


def git(*args: str) -> str:
    r = subprocess.run(["git", *args], capture_output=True, text=True, cwd=REPO)
    if r.returncode != 0:
        print(f"REFUSING: git {' '.join(args[:2])} failed: {r.stderr.strip()[:300]}")
        sys.exit(4)
    return r.stdout


def blob(commit: str, rel: str) -> bytes:
    """A tracked file as the commit has it."""
    r = subprocess.run(["git", "show", f"{commit}:{rel}"], capture_output=True, cwd=REPO)
    if r.returncode != 0:
        print(f"REFUSING: cannot read {rel} from commit {commit[:12]}: {r.stderr.decode(errors='replace').strip()[:300]}")
        sys.exit(4)
    return r.stdout


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("out", type=Path)
    ap.add_argument("--request", type=Path, default=None, help="review request to place at the package root")
    ap.add_argument("--exclude", action="append", default=[], help="repository-relative path prefix to leave out (repeatable)")
    ap.add_argument("--allow-dirty", action="store_true",
                    help="package a checkout whose tracked files differ from the commit (the manifest lists them)")
    args = ap.parse_args()
    commit = git("rev-parse", "HEAD").strip()
    tree = git("rev-parse", f"{commit}^{{tree}}").strip()        # of THAT commit, whatever HEAD is by now
    # tracked files that differ from the commit (staged or not); `-z` keeps odd names whole
    dirty = sorted(x[3:] for x in git("status", "--porcelain", "--untracked-files=no", "-z").split("\0") if x)
    if dirty and not args.allow_dirty:
        print(f"REFUSING: {len(dirty)} tracked file(s) differ from commit {commit[:12]}; commit them, package a clean "
              "checkout of the commit (git worktree add --detach <dir> HEAD), or pass --allow-dirty:\n  " + "\n  ".join(dirty[:20]))
        sys.exit(3)
    # what the commit holds (its tree, not the index)
    tracked = set(git("ls-tree", "-r", "--name-only", "-z", commit).split("\0"))
    differs = set(dirty)

    def read(rel: str, path: Path) -> bytes:
        return blob(commit, rel) if rel in tracked and rel not in differs else path.read_bytes()
    out = args.out.resolve()
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    home = Path.home()
    user = home.name
    subs = [(str(REPO), "<repo>"), (str(home), "<home>")]
    secrets = [user, *git_identity()]
    warnings: set[str] = set()
    def wanted(rel: Path) -> bool:
        return not (set(rel.parts) & EXCLUDE_PARTS) and not any(str(rel).startswith(x) for x in args.exclude)

    files: list[Path] = []
    # what the commit holds, chosen from the commit's own list of paths (on disk or not)
    patterns = [pattern_regex(x) for x in INCLUDE]
    for rel in sorted(tracked):
        if rel and any(rx.match(rel) for rx in patterns) and wanted(Path(rel)):
            files.append(REPO / rel)
    # what it does not hold (untracked or ignored files): only these come from walking the working directory
    for pattern in INCLUDE:
        for p in sorted(REPO.glob(pattern)):
            rel = p.relative_to(REPO)
            if p.is_file() and str(rel) not in tracked and wanted(rel):
                files.append(p)
    files = sorted(set(files))
    problems: list[str] = []
    total = 0
    outside: list[str] = []         # included, but not part of the commit
    for p in files:
        rel = p.relative_to(REPO)
        raw = read(str(rel), p)
        text = raw.decode(errors="replace")
        if str(rel) not in tracked:
            outside.append(f"{rel}  sha256 {hashlib.sha256(raw).hexdigest()}")
        for a, b in subs:
            text = text.replace(a, b)
        for i, secret in enumerate(secrets):
            if secret and secret.lower() in text.lower():
                problems.append(f"{rel}: contains local identity value #{i}")
        for m in EMAIL.findall(text):
            warnings.add(f"{rel}: e-mail address at {m.split('@')[1]}")
        dst = out / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(text)
        total += len(text)
    if args.request:
        rel = str(args.request)
        raw = read(rel, REPO / args.request)
        text = raw.decode(errors="replace")
        if rel not in tracked:
            outside.append(f"{rel} (as REVIEW_REQUEST.md)  sha256 {hashlib.sha256(raw).hexdigest()}")
        for a, b in subs:
            text = text.replace(a, b)
        for i, secret in enumerate(secrets):
            if secret and secret.lower() in text.lower():
                problems.append(f"{rel}: contains local identity value #{i}")
        (out / "REVIEW_REQUEST.md").write_text(text)
    left_out = ["data/public/*/video.mp4 (public test clips, ~241 MB)",
                "data/captures/** (private footage of the project owner: videos, timestamps, annotations; never leaves the machine)",
                "bench/results/**/*.mp4, *.jpg (renders of that footage)", "swift/*/Tests/**/Fixtures/fixtures.bin (binary parity fixtures)",
                "models/**/*.mlpackage, *.task (weights)",
                "bench/results/*/*/*/*/frames.npz (raw per-frame arrays)", "docs/hardware/*/formats-*.json (raw format dump; formats.md is its summary)",
                "deep-research/ (the six source reports; docs/research/synthesis.md is the reading of them)", "external/ (third-party clones)"]
    left_out += [f"{x} (left out of this package on purpose)" for x in args.exclude]
    source = f"Made from commit {commit} (tree {tree}).\n"
    source += ("Tracked files are exactly that commit's.\n" if not dirty else
               "NOT that commit: these tracked files differed from it when the package was made:\n"
               + "\n".join(f"  {x}" for x in dirty) + "\n")
    if outside:
        source += ("Included but not part of the commit (untracked or ignored files, as they were on disk):\n"
                   + "\n".join(f"  {x}" for x in outside) + "\n")
    (out / "MANIFEST.txt").write_text(
        source + "\nFiles in this package (paths relative to the repository root):\n" + "\n".join(f"  {p.relative_to(REPO)}" for p in files)
        + "\n\nNot included:\n" + "\n".join(f"  {x}" for x in left_out) + "\n")
    listing = "".join(f"{hashlib.sha256(q.read_bytes()).hexdigest()}  {q.relative_to(out)}\n"
                      for q in sorted(out.rglob("*")) if q.is_file())
    (out / "PACKAGE.sha256").write_text(listing)
    print(f"{len(files)} files, {total / 1e6:.2f} MB of text -> {out}")
    print(f"package: sha256 of PACKAGE.sha256 = {hashlib.sha256(listing.encode()).hexdigest()}")
    print(f"source: commit {commit[:12]}" + (f", {len(dirty)} tracked file(s) differing (listed in the manifest)" if dirty else ", clean")
          + (f", {len(outside)} included file(s) outside the commit" if outside else ""))
    for wline in sorted(warnings):
        print(f"note: {wline} (not the local identity; kept)")
    if problems:
        print("REFUSING: personal data found:\n  " + "\n  ".join(sorted(set(problems))))
        shutil.rmtree(out)
        sys.exit(2)


if __name__ == "__main__":
    main()
