#!/usr/bin/env python
"""Local web UI for human ground-truth labels (pinch contact, fingertips, hand count).

    uv run python scripts/label_tool.py <recording-name-or-path> [--per-segment 8] [--pinch-per-segment 24] [--port 8765]

Serves on 127.0.0.1 only, prints the URL, does not open a browser. Frames are decoded once,
sequentially from frame 0 with ``Recording.frames()`` (seeking is not frame-accurate on these
VFR videos), and kept as in-memory JPEGs; nothing is written to disk except ``<recording>/labels.json``.
No tracker output is read or shown: the labels must be independent of the models they judge.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import threading
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import cv2

from aircontrol import labels as L
from aircontrol.recording.recording import Recording

REPO = Path(__file__).resolve().parents[2]
JPEG_QUALITY = 92


def resolve_recording(arg: str) -> Path:
    p = Path(arg).expanduser()
    if p.is_dir():
        return p.resolve()
    for base in (REPO / "data" / "captures", REPO / "data" / "public"):
        if (base / arg).is_dir():
            return (base / arg).resolve()
    sys.exit(f"recording not found: {arg} (tried as a path and under data/captures, data/public)")


class FrameStore:
    """Decodes the sampled frames once, in order, into in-memory JPEGs (background thread)."""

    def __init__(self, rec: Recording, wanted: list[int]):
        self.rec = rec
        self.wanted = sorted(set(wanted))
        self.jpegs: dict[int, bytes] = {}
        self.events = {f: threading.Event() for f in self.wanted}
        self.error: str | None = None
        self.finished = False
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self.thread.start()

    def _run(self):
        want = set(self.wanted)
        try:
            if self.wanted:
                for i, _t, rgb in self.rec.frames(stop=self.wanted[-1] + 1):
                    if i in want:
                        ok, buf = cv2.imencode(".jpg", cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR),
                                               [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
                        if ok:
                            self.jpegs[i] = buf.tobytes()
                        self.events[i].set()
        except Exception as e:  # noqa: BLE001 - surfaced to the UI
            self.error = f"decode failed: {e!r}"
        finally:
            self.finished = True
            for ev in self.events.values():
                ev.set()

    def get(self, frame: int, timeout: float = 600.0) -> bytes | None:
        ev = self.events.get(frame)
        if ev is None:
            return None
        ev.wait(timeout)
        return self.jpegs.get(frame)

    @property
    def n_ready(self) -> int:
        return len(self.jpegs)


class App:
    def __init__(self, root: Path, rec: Recording, doc: dict):
        self.root = root
        self.rec = rec
        self.doc = doc
        self.lock = threading.Lock()
        self.store = FrameStore(rec, [e["frame"] for e in doc["frames"]])
        segs = (rec.annotations or {}).get("segments") or []
        self.segments = {i: {"label": s.get("label"), "prompt": s.get("prompt", ""),
                             "expected_count": s.get("expected_count")} for i, s in enumerate(segs)}

    def state(self) -> dict:
        with self.lock:
            return {"recording": self.doc["recording"], "image_size": self.doc["image_size"],
                    "frames": self.doc["frames"], "segments": self.segments,
                    "progress": L.progress(self.doc), **self.decode_status()}

    def decode_status(self) -> dict:
        return {"decoded": self.store.n_ready, "to_decode": len(self.store.wanted),
                "decode_error": self.store.error, "decode_finished": self.store.finished}

    def update(self, frame: int, update: dict) -> dict:
        with self.lock:
            entry = L.apply_update(self.doc, frame, update)
            L.save_labels(L.labels_path(self.root), self.doc)
            return {"entry": dict(entry), "progress": L.progress(self.doc)}


def make_handler(app: App, port: int):
    allowed_hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}
    frame_re = re.compile(r"^/frame/(\d+)\.jpg$")

    class Handler(BaseHTTPRequestHandler):
        server_version = "label_tool"

        def log_message(self, fmt, *args):  # quiet
            pass

        def _host_ok(self) -> bool:
            if self.headers.get("Host") not in allowed_hosts:  # DNS-rebinding guard
                self.send_error(HTTPStatus.FORBIDDEN)
                return False
            return True

        def _send(self, code: int, body: bytes, ctype: str):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Security-Policy",
                             "default-src 'self'; img-src 'self' blob: data:; style-src 'unsafe-inline'; "
                             "script-src 'unsafe-inline'; connect-src 'self'")
            self.end_headers()
            self.wfile.write(body)

        def _json(self, code: int, obj):
            self._send(code, json.dumps(obj).encode(), "application/json")

        def do_GET(self):
            if not self._host_ok():
                return
            path = self.path.split("?", 1)[0]
            if path in ("/", "/index.html"):
                self._send(200, PAGE.encode(), "text/html; charset=utf-8")
            elif path == "/api/state":
                self._json(200, app.state())
            elif path == "/api/status":
                with app.lock:
                    prog = L.progress(app.doc)
                self._json(200, {"progress": prog, **app.decode_status()})
            elif m := frame_re.match(path):
                jpg = app.store.get(int(m.group(1)))
                if jpg is None:
                    self._json(404, {"error": app.store.error or "frame not in sample / not decodable"})
                else:
                    self._send(200, jpg, "image/jpeg")
            else:
                self._json(404, {"error": "not found"})

        def do_POST(self):
            if not self._host_ok():
                return
            if self.path != "/api/label":
                return self._json(404, {"error": "not found"})
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if n > 65536:
                    raise ValueError("body too large")
                body = json.loads(self.rfile.read(n) or b"{}")
                res = app.update(int(body["frame"]), dict(body["update"]))
            except (KeyError, ValueError, TypeError) as e:
                return self._json(400, {"error": str(e)})
            except OSError as e:
                return self._json(500, {"error": f"save failed: {e}"})
            self._json(200, res)

    return Handler


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("recording")
    ap.add_argument("--per-segment", type=int, default=L.SamplingParams().per_segment)
    ap.add_argument("--pinch-per-segment", type=int, default=L.SamplingParams().pinch_per_segment)
    ap.add_argument("--uniform-n", type=int, default=L.SamplingParams().uniform_n,
                    help="frames to sample when the recording has no segments")
    ap.add_argument("--port", type=int, default=8765, help="0 = pick a free port")
    args = ap.parse_args()

    root = resolve_recording(args.recording)
    rec = Recording.load(root)
    params = L.SamplingParams(per_segment=args.per_segment, pinch_per_segment=args.pinch_per_segment,
                              uniform_n=args.uniform_n)
    doc, n_added = L.prepare(root, rec.timestamps_s, rec.annotations, rec.frame_size(), rec.rotate_cw_deg,
                             params, recording=rec.slug)
    if any(e["frame"] >= rec.n_frames for e in doc["frames"]):
        sys.exit("labels.json references frames beyond the end of the video")
    app = App(root, rec, doc)
    app.store.start()

    server = ThreadingHTTPServer(("127.0.0.1", args.port), None)
    port = server.server_address[1]
    server.RequestHandlerClass = make_handler(app, port)
    prog = L.progress(doc)
    print(f"{rec.slug}: {prog['total']} frames sampled ({n_added} new), {prog['done']} already labelled")
    print(f"labels: {L.labels_path(root)}")
    print(f"open http://127.0.0.1:{port}/   (Ctrl-C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


PAGE = r"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Air Control labels</title>
<link rel="icon" href="data:,">
<style>
*{box-sizing:border-box}
html,body{margin:0;height:100%;background:#111;color:#ddd;font:14px/1.4 -apple-system,system-ui,sans-serif}
#app{display:flex;height:100vh}
#stage{flex:1;position:relative;display:flex;align-items:center;justify-content:center;overflow:hidden}
#imgwrap{position:relative;cursor:crosshair}
#img,#ov{position:absolute;left:0;top:0}
#img{user-select:none;-webkit-user-drag:none}
#side{width:360px;padding:10px 12px;background:#1b1b1b;overflow-y:auto;border-left:1px solid #333}
#mag{position:relative;width:336px;height:336px;background:#000;border:1px solid #444}
#mag canvas{position:absolute;left:0;top:0}
h2{font-size:13px;margin:12px 0 4px;color:#999;text-transform:uppercase;letter-spacing:.05em}
.row{display:flex;gap:6px;flex-wrap:wrap;margin:4px 0}
.opt{padding:3px 8px;border:1px solid #444;border-radius:4px;color:#aaa}
.opt.on{background:#2d6cdf;border-color:#2d6cdf;color:#fff}
.opt.warn.on{background:#b5651d;border-color:#b5651d}
#prompt{font-size:15px;color:#fff;margin:4px 0}
#seg{font-weight:600;color:#8fd}
#prog{font-size:16px;color:#fff}
#bar{height:6px;background:#333;border-radius:3px;overflow:hidden;margin:4px 0}
#barin{height:100%;background:#3a3;width:0}
#status{min-height:1.4em;color:#9c9}
#status.err{color:#f66;font-weight:700}
#msg{position:absolute;top:8px;left:50%;transform:translateX(-50%);background:#000c;padding:4px 10px;border-radius:4px;display:none}
#done{position:absolute;inset:0;background:#000d;display:none;align-items:center;justify-content:center;z-index:5}
#done div{background:#1d3b1d;border:2px solid #3a3;padding:24px 32px;border-radius:8px;font-size:18px;color:#fff;max-width:520px}
#help{font-size:12px;color:#aaa}
#help td{padding:1px 6px 1px 0;vertical-align:top}
kbd{background:#333;border:1px solid #555;border-radius:3px;padding:0 4px;font:12px monospace;color:#fff}
.T{color:#ff9f1a}.I{color:#24d6ff}
</style></head><body>
<svg width="0" height="0" style="position:absolute">
 <filter id="g1" color-interpolation-filters="sRGB"><feComponentTransfer>
  <feFuncR type="gamma" amplitude="1" exponent="0.6"/><feFuncG type="gamma" amplitude="1" exponent="0.6"/><feFuncB type="gamma" amplitude="1" exponent="0.6"/>
 </feComponentTransfer></filter>
 <filter id="g2" color-interpolation-filters="sRGB"><feComponentTransfer>
  <feFuncR type="gamma" amplitude="1.15" exponent="0.4"/><feFuncG type="gamma" amplitude="1.15" exponent="0.4"/><feFuncB type="gamma" amplitude="1.15" exponent="0.4"/>
 </feComponentTransfer></filter>
</svg>
<div id="app">
 <div id="stage">
  <div id="imgwrap"><img id="img" alt=""><canvas id="ov"></canvas></div>
  <div id="msg"></div>
  <div id="done"><div><b>All done.</b><br><br><span id="donetext"></span><br><br>
   Every label is already saved to <code>labels.json</code>. You can close this tab and stop the server with Ctrl-C.<br><br>
   <small>Press <kbd>Esc</kbd> to keep reviewing.</small></div></div>
 </div>
 <div id="side">
  <div id="prog">-</div><div id="bar"><div id="barin"></div></div>
  <div id="status">loading...</div>
  <h2>Context</h2>
  <div><span id="seg"></span> <span id="fi" style="color:#888"></span></div>
  <div id="prompt"></div>
  <h2>Magnifier <span id="zl" style="text-transform:none"></span></h2>
  <div id="mag"><canvas id="magc" width="336" height="336"></canvas><canvas id="mago" width="336" height="336"></canvas></div>
  <h2>Hands visible</h2>
  <div class="row" id="hands"></div>
  <h2>Thumb tip &amp; index tip touching?</h2>
  <div class="row" id="pinch"></div>
  <h2>Clicks</h2>
  <div><span class="T">&#9679; thumb</span> <span id="tpos">-</span><br><span class="I">&#9679; index</span> <span id="ipos">-</span></div>
  <div class="row"><span class="opt warn" id="skipb">skipped</span>
   <label style="margin-left:auto"><input type="checkbox" id="auto" checked> auto-advance</label></div>
  <h2>Keys</h2>
  <table id="help">
   <tr><td>click</td><td>1st = <span class="T">thumb tip</span>, 2nd = <span class="I">index tip</span></td></tr>
   <tr><td><kbd>0</kbd><kbd>1</kbd><kbd>2</kbd></td><td>hands visible</td></tr>
   <tr><td><kbd>T</kbd> <kbd>A</kbd> <kbd>U</kbd></td><td>touching / apart / unclear</td></tr>
   <tr><td><kbd>Z</kbd> <kbd>&#9003;</kbd></td><td>undo last click</td></tr>
   <tr><td><kbd>C</kbd></td><td>clear both clicks</td></tr>
   <tr><td><kbd>S</kbd></td><td>skip / unskip frame</td></tr>
   <tr><td><kbd>&#8592;</kbd> <kbd>&#8594;</kbd> <kbd>&#9166;</kbd></td><td>previous / next</td></tr>
   <tr><td><kbd>N</kbd></td><td>next unlabelled frame</td></tr>
   <tr><td><kbd>G</kbd></td><td>display brightness (view only)</td></tr>
   <tr><td><kbd>M</kbd></td><td>magnifier zoom</td></tr>
  </table>
  <p style="font-size:12px;color:#888">Two hands: label the hand doing the prompted gesture. Auto-advance fires once hands, pinch and both tips are set (or hands = 0). Tips you cannot see: leave unclicked and press <kbd>&#9166;</kbd>.</p>
 </div>
</div>
<script>
"use strict";
const $ = id => document.getElementById(id);
const img = $("img"), ov = $("ov"), magc = $("magc"), mago = $("mago"), wrap = $("imgwrap");
const FILTERS = [["normal","none"],["bright","brightness(1.7)"],["gamma 0.6","url(#g1)"],["gamma 0.4","url(#g2)"]];
const ZOOMS = [3, 6, 10];
let S = null, cur = 0, W = 1, H = 1, scale = 1, filt = 0, zoom = 1, cursor = null, doneDismissed = false;
let saveChain = Promise.resolve(), pending = 0;
const blobs = new Map();  // frame -> object URL (memory only)

function msg(t){ const m=$("msg"); m.textContent=t; m.style.display="block"; clearTimeout(msg.t); msg.t=setTimeout(()=>m.style.display="none",1200); }
function status(t, err){ const s=$("status"); s.textContent=t; s.className=err?"err":""; }
function isDone(e){ if(e.skipped) return true; if(e.hands_visible===0) return true; return (e.hands_visible===1||e.hands_visible===2) && e.pinch!==null; }
function isComplete(e){ return e.skipped || e.hands_visible===0 || (isDone(e) && e.thumb_tip_px && e.index_tip_px); }
function entry(){ return S.frames[cur]; }

async function getBlob(frame){
  if (blobs.has(frame)) return blobs.get(frame);
  const p = fetch(`/frame/${frame}.jpg`, {cache:"no-store"}).then(r => { if(!r.ok) throw new Error("frame "+frame+" unavailable"); return r.blob(); })
    .then(b => URL.createObjectURL(b));
  blobs.set(frame, p);
  p.catch(() => blobs.delete(frame));
  return p;
}
function prefetch(){
  const keep = new Set();
  for (let k = cur-2; k <= cur+3; k++) if (k>=0 && k<S.frames.length) keep.add(S.frames[k].frame);
  for (const [f,p] of blobs) if (!keep.has(f)) { blobs.delete(f); p.then(u=>URL.revokeObjectURL(u)).catch(()=>{}); }
  for (const f of keep) getBlob(f).catch(()=>{});
}

function layout(){
  const st = $("stage"); const sw = st.clientWidth - 16, sh = st.clientHeight - 16;
  scale = Math.min(sw / W, sh / H);
  const w = Math.round(W*scale), h = Math.round(H*scale);
  wrap.style.width = w+"px"; wrap.style.height = h+"px";
  img.style.width = w+"px"; img.style.height = h+"px";
  ov.width = w; ov.height = h;
  drawOverlay(); drawMag();
}

function marker(ctx, x, y, color, r){
  ctx.strokeStyle = "#000"; ctx.lineWidth = 3;
  ctx.beginPath(); ctx.arc(x,y,r,0,7); ctx.stroke();
  ctx.strokeStyle = color; ctx.lineWidth = 1.5;
  ctx.beginPath(); ctx.arc(x,y,r,0,7); ctx.stroke();
  ctx.beginPath(); ctx.moveTo(x-r-4,y); ctx.lineTo(x-2,y); ctx.moveTo(x+2,y); ctx.lineTo(x+r+4,y);
  ctx.moveTo(x,y-r-4); ctx.lineTo(x,y-2); ctx.moveTo(x,y+2); ctx.lineTo(x,y+r+4); ctx.stroke();
}
function drawOverlay(){
  const ctx = ov.getContext("2d"); ctx.clearRect(0,0,ov.width,ov.height);
  if (!S) return; const e = entry();
  if (e.thumb_tip_px) marker(ctx, e.thumb_tip_px[0]*scale, e.thumb_tip_px[1]*scale, "#ff9f1a", 5);
  if (e.index_tip_px) marker(ctx, e.index_tip_px[0]*scale, e.index_tip_px[1]*scale, "#24d6ff", 5);
}
function drawMag(){
  const z = ZOOMS[zoom], N = magc.width, src = N / z;
  $("zl").textContent = z + "x";
  const ctx = magc.getContext("2d"); ctx.fillStyle = "#000"; ctx.fillRect(0,0,N,N);
  const o = mago.getContext("2d"); o.clearRect(0,0,N,N);
  magc.style.filter = FILTERS[filt][1];
  if (!S || !cursor || !img.complete || !img.naturalWidth) return;
  const x0 = cursor[0] - src/2, y0 = cursor[1] - src/2;
  ctx.imageSmoothingEnabled = false;
  // clip the source rect to the image so every browser draws it
  const sx = Math.max(0,x0), sy = Math.max(0,y0), ex = Math.min(W,x0+src), ey = Math.min(H,y0+src);
  if (ex > sx && ey > sy) ctx.drawImage(img, sx, sy, ex-sx, ey-sy, (sx-x0)*z, (sy-y0)*z, (ex-sx)*z, (ey-sy)*z);
  const e = entry();
  if (e.thumb_tip_px) marker(o, (e.thumb_tip_px[0]-x0)*z, (e.thumb_tip_px[1]-y0)*z, "#ff9f1a", 7);
  if (e.index_tip_px) marker(o, (e.index_tip_px[0]-x0)*z, (e.index_tip_px[1]-y0)*z, "#24d6ff", 7);
  o.strokeStyle = "#fff8"; o.lineWidth = 1;
  o.beginPath(); o.moveTo(N/2,0); o.lineTo(N/2,N/2-6); o.moveTo(N/2,N/2+6); o.lineTo(N/2,N);
  o.moveTo(0,N/2); o.lineTo(N/2-6,N/2); o.moveTo(N/2+6,N/2); o.lineTo(N,N/2); o.stroke();
}

function opts(el, values, labels, sel){
  el.innerHTML = ""; values.forEach((v,i) => { const s=document.createElement("span"); s.className="opt"+(v===sel?" on":""); s.textContent=labels[i]; el.appendChild(s); });
}
function renderSide(){
  const e = entry(), p = S.progress;
  $("prog").textContent = `frame ${cur+1} / ${S.frames.length}  -  done ${p.done} / ${p.total}` + (p.skipped?`  (${p.skipped} skipped)`:"") + (p.missing_tips?`  (${p.missing_tips} without tips)`:"");
  $("barin").style.width = (100*p.done/Math.max(1,p.total))+"%";
  const sg = e.segment_index!==null && S.segments[e.segment_index] || null;
  $("seg").textContent = e.segment || "(no segment)";
  $("fi").textContent = `#${e.frame}  t=${e.t_capture_s.toFixed(3)}s` + (sg && sg.expected_count ? `  expected ${sg.expected_count}` : "");
  $("prompt").textContent = sg ? (sg.prompt || "") : "";
  opts($("hands"), [0,1,2], ["0","1","2"], e.hands_visible);
  opts($("pinch"), ["touching","apart","unclear"], ["T touching","A apart","U unclear"], e.pinch);
  const f = v => v ? `${v[0].toFixed(1)}, ${v[1].toFixed(1)}` : "-";
  $("tpos").textContent = f(e.thumb_tip_px); $("ipos").textContent = f(e.index_tip_px);
  $("skipb").className = "opt warn" + (e.skipped?" on":"");
  img.style.filter = FILTERS[filt][1];
  $("done").style.display = (p.done===p.total && p.total>0 && !doneDismissed) ? "flex" : "none";
  $("donetext").textContent = `${p.total} frames: ${p.done-p.skipped} labelled, ${p.skipped} skipped` + (p.missing_tips?`, ${p.missing_tips} without fingertip clicks`:"") + ".";
}
// A label always goes to the frame that is ON SCREEN. `cur` moves as soon as a key is pressed, but the
// picture arrives later; until it has loaded, labelling input is refused (the old picture is dimmed).
let shownFrame = null, loadingFrame = null;
function ready(){ return S && shownFrame === entry().frame; }
async function show(i){
  cur = Math.max(0, Math.min(S.frames.length-1, i));
  renderSide(); drawOverlay();
  const want = entry().frame;
  if (shownFrame !== want) img.style.opacity = 0.35;
  try {
    const url = await getBlob(want);
    if (entry().frame !== want) return;
    loadingFrame = want;
    img.src = url;
  } catch(err){ status(String(err.message||err), true); }
  prefetch();
}
img.onload = () => { W = img.naturalWidth; H = img.naturalHeight; shownFrame = loadingFrame; img.style.opacity = 1; layout(); };

function save(update){
  const e = entry(); Object.assign(e, update);
  if (update.hands_visible === 0){ e.pinch = null; e.thumb_tip_px = null; e.index_tip_px = null; }
  const frame = e.frame; pending++;
  status("saving...");
  saveChain = saveChain.then(() => fetch("/api/label", {method:"POST", headers:{"Content-Type":"application/json"}, body: JSON.stringify({frame, update})}))
    .then(async r => { const j = await r.json(); if(!r.ok) throw new Error(j.error||r.status); return j; })
    .then(j => { const k = S.frames.findIndex(x => x.frame===j.entry.frame); if (k>=0) S.frames[k] = j.entry; S.progress = j.progress;
                 pending--; if(!pending) status("saved"); renderSide(); drawOverlay(); drawMag(); })
    .catch(err => { pending--; status("SAVE FAILED: " + (err.message||err) + " - reload the page", true); });
  renderSide(); drawOverlay(); drawMag();
  if ($("auto").checked && isComplete(e)) {
    const at = cur; setTimeout(() => { if (cur === at) advance(); }, 180);
  }
}
function nextUnlabelled(from){
  for (let k = 1; k <= S.frames.length; k++){ const j = (from + k) % S.frames.length; if (!isDone(S.frames[j])) return j; }
  return -1;
}
function advance(){
  if (cur+1 < S.frames.length && !isDone(S.frames[cur+1])) return show(cur+1);
  const j = nextUnlabelled(cur);
  if (j < 0) { doneDismissed = false; renderSide(); return; }
  show(j);
}

wrap.addEventListener("mousemove", ev => { const r = img.getBoundingClientRect(); cursor = [(ev.clientX-r.left)/r.width*W, (ev.clientY-r.top)/r.height*H]; drawMag(); });
wrap.addEventListener("click", ev => {
  if (!S) return;
  if (!ready()) { msg("picture still loading - click again"); return; }
  const r = img.getBoundingClientRect();
  const p = [Math.min(W, Math.max(0, (ev.clientX-r.left)/r.width*W)), Math.min(H, Math.max(0, (ev.clientY-r.top)/r.height*H))];
  const e = entry();
  if (!e.thumb_tip_px) save({thumb_tip_px: p});
  else if (!e.index_tip_px) save({index_tip_px: p});
  else msg("both tips set - Z to undo, C to clear");
});

document.addEventListener("keydown", ev => {
  if (!S || ev.metaKey || ev.ctrlKey || ev.altKey) return;
  const k = ev.key, e = entry();
  if (k === "Escape") { doneDismissed = true; renderSide(); return; }
  if ("012tTaAuUzZcCsS".includes(k) || k === "Backspace") {
    if (!ready()) { msg("picture still loading - press again"); ev.preventDefault(); return; }
  }
  if (k === "0" || k === "1" || k === "2") save({hands_visible: +k});
  else if (k === "t" || k === "T") save({pinch: "touching"});
  else if (k === "a" || k === "A") save({pinch: "apart"});
  else if (k === "u" || k === "U") save({pinch: "unclear"});
  else if (k === "z" || k === "Z" || k === "Backspace") {
    if (e.index_tip_px) save({index_tip_px: null}); else if (e.thumb_tip_px) save({thumb_tip_px: null}); else msg("no click to undo");
  }
  else if (k === "c" || k === "C") save({thumb_tip_px: null, index_tip_px: null});
  else if (k === "s" || k === "S") save({skipped: !e.skipped});
  else if (k === "ArrowRight" || k === "Enter") show(cur+1);
  else if (k === "ArrowLeft") show(cur-1);
  else if (k === "n" || k === "N") { const j = nextUnlabelled(cur); if (j<0) msg("nothing left to label"); else show(j); }
  else if (k === "g" || k === "G") { filt = (filt+1) % FILTERS.length; msg("display: " + FILTERS[filt][0]); renderSide(); drawMag(); }
  else if (k === "m" || k === "M") { zoom = (zoom+1) % ZOOMS.length; drawMag(); }
  else return;
  ev.preventDefault();
});
window.addEventListener("resize", () => { if (S) layout(); });
window.addEventListener("beforeunload", ev => { if (pending) { ev.preventDefault(); ev.returnValue = ""; } });

async function pollDecode(){
  try {
    const r = await (await fetch("/api/status", {cache:"no-store"})).json();
    if (r.decode_error) { status(r.decode_error, true); return; }
    if (!r.decode_finished) { if (!pending) status(`decoding frames ${r.decoded} / ${r.to_decode} (sequential, labelling works meanwhile)`); setTimeout(pollDecode, 1500); }
    else if (!pending) status("ready");
  } catch(err) { setTimeout(pollDecode, 3000); }
}
(async () => {
  S = await (await fetch("/api/state", {cache:"no-store"})).json();
  W = S.image_size[0]; H = S.image_size[1];
  if (!S.frames.length) { status("no frames sampled", true); return; }
  const first = S.frames.findIndex(e => !isDone(e));
  layout(); show(first < 0 ? 0 : first); pollDecode();
})();
</script></body></html>
"""

if __name__ == "__main__":
    main()
