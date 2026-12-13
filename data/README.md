# Data

Recordings are not committed (size, and they show real people's hands and sometimes faces).

* `public/` — 12 freely licensed clips used for harness development and model-to-model comparison.
  `public/manifest.json` (committed) lists the source, author, licence and checksum of each;
  `docs/research/public-footage.md` describes them. They are **not** the product's camera geometry.
  Two of the sign-language clips appear to show school students; treat them accordingly and do not
  redistribute derived images.
* `captures/` — footage recorded with the ACProbe app in the real placement (`probe.sh pull <name>`).
  Each capture is a directory with `video.mp4`, `timestamps.json` (sensor timestamps per frame) and,
  once labelled, `annotations.json`.
* `testimages/` — MediaPipe's own Apache-2.0 test images, for adapter sanity checks.

A recording directory is what `aircontrol.recording.Recording.load()` reads:
`video.mp4`, optional `meta.json`, `timestamps.npy`, `annotations.json`.
