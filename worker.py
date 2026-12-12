"""Gorics free worker — Codespaces(2 vCPU / 8 GB)에서 TTS·ffmpeg 렌더를 받는 HTTP 워커.

VM(956MB)이 TTS·렌더를 혼자 떠안아 슬롯이 죽던 문제를 덜기 위해 만든 원격 다리다.
전송 계층은 HTTP 하나로 두고, 모달(scrolliq-tts / scrolliq-render)과 같은 의미의
두 엔드포인트를 제공한다.

  GET  /health                 → {"ok": true, ...}
  POST /synth   (JSON)         → wav 바이트. body {"text","voice","speed","lang","steps"}
  POST /render  (multipart)    → tar.gz. files(tar.gz)+argv(JSON)+out_paths(JSON)

모든 요청은 X-Worker-Key 헤더가 환경변수 WORKER_KEY 와 같아야 한다(WORKER_KEY 가
비어 있으면 잠금 없이 동작하되 /health 에 locked=false 로 표시한다).
"""
from __future__ import annotations

import io
import json
import os
import resource
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import JSONResponse, Response

WORKER_KEY = os.environ.get("WORKER_KEY", "")
app = FastAPI(title="gorics-free-worker")
_model = None
_voice_cache: dict = {}


def _auth(key: str | None):
    if WORKER_KEY and key != WORKER_KEY:
        raise HTTPException(status_code=401, detail="bad key")


def _mem():
    try:
        with open("/proc/meminfo") as fh:
            info = {ln.split(":")[0]: int(ln.split()[1]) for ln in fh if ":" in ln}
        return {"total_mb": info.get("MemTotal", 0) // 1024,
                "avail_mb": info.get("MemAvailable", 0) // 1024}
    except Exception:
        return {}


def _get_model():
    global _model
    if _model is None:
        from supertonic import TTS
        threads = max(1, int(os.environ.get("SUPERTONIC_THREADS", "2")))
        _model = TTS(model="supertonic-3", intra_op_num_threads=threads,
                     inter_op_num_threads=1)
    return _model


@app.get("/health")
def health():
    return {"ok": True, "ts": int(time.time()), "host": os.uname().nodename,
            "cpus": os.cpu_count(), "mem": _mem(), "model_loaded": _model is not None,
            "ffmpeg": _ffmpeg_bin(), "locked": bool(WORKER_KEY),
            "rss_mb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // 1024}


def _ffmpeg_bin() -> str:
    exe = shutil.which("ffmpeg")
    if exe:
        return exe
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except Exception:
        return ""


@app.post("/synth")
async def synth(request: Request, x_worker_key: str | None = Header(default=None)):
    _auth(x_worker_key)
    req = json.loads(await request.body() or b"{}")
    text = (req.get("text") or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="empty text")
    voice_name = req.get("voice", "M1")
    speed = float(req.get("speed", 1.0))
    lang = req.get("lang", "ko")
    steps = int(req.get("steps", 10))
    t0 = time.time()
    try:
        model = _get_model()
        voice = _voice_cache.get(voice_name)
        if voice is None:
            voice = model.get_voice_style(voice_name)
            _voice_cache[voice_name] = voice
        wav, _ = model.synthesize(text, voice, total_steps=steps, speed=speed, lang=lang)
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as fh:
            path = fh.name
        model.save_audio(wav, path)
        with open(path, "rb") as fh:
            data = fh.read()
        os.unlink(path)
    except Exception as exc:  # noqa: BLE001
        return JSONResponse(status_code=500,
                            content={"error": f"{type(exc).__name__}: {exc}"[:400]})
    return Response(content=data, media_type="audio/wav", headers={
        "X-Cpu-S": f"{time.time() - t0:.2f}", "X-Chars": str(len(text)),
        "X-Elapsed": f"{time.time() - t0:.2f}"})


@app.post("/render")
async def render(request: Request, x_worker_key: str | None = Header(default=None)):
    _auth(x_worker_key)
    form = await request.form()
    blob = form.get("files")
    if blob is None:
        raise HTTPException(status_code=400, detail="files(tar.gz) required")
    raw = await blob.read() if hasattr(blob, "read") else bytes(blob)
    argv = json.loads(form.get("argv") or "[]")
    out_paths = json.loads(form.get("out_paths") or "[]")
    ff = _ffmpeg_bin()
    work = tempfile.mkdtemp(prefix="render-")
    t0 = time.time()
    logs: list[str] = []
    try:
        with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as tf:
            for m in tf.getmembers():
                if m.name.startswith("/") or ".." in m.name:
                    raise HTTPException(status_code=400, detail="bad path")
            tf.extractall(work)
        rc = 0
        for cmd in argv:
            cmd = [ff if c == "ffmpeg" else c for c in cmd]
            p = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=1500)
            logs.append(p.stderr[-4000:])
            if p.returncode != 0:
                rc = p.returncode
                break
        out = io.BytesIO()
        with tarfile.open(fileobj=out, mode="w:gz") as tf:
            for name in out_paths:
                full = os.path.join(work, name)
                if os.path.exists(full):
                    tf.add(full, arcname=name)
        return Response(content=out.getvalue(), media_type="application/gzip",
                        headers={"X-Rc": str(rc), "X-Cpu-S": f"{time.time() - t0:.2f}"})
    finally:
        shutil.rmtree(work, ignore_errors=True)
