# free-worker

A small HTTP worker that turns a GitHub Codespace (2 vCPU / 8 GB) into a remote endpoint for
speech synthesis and ffmpeg rendering — useful when a small VPS or VM does not have enough
memory to run audio and video jobs side by side.

It is a single FastAPI app (`worker.py`, one dependency-light file) plus a `.devcontainer` and
two shell scripts, so any GitHub account can boot a working worker from a Codespace without a
GPU, a paid server, or a proprietary job queue.

## Endpoints

All endpoints are served on `127.0.0.1:8080` inside the Codespace.

- `GET /health` — returns JSON status: `ok`, `ts`, `host`, `cpus`, `mem` (`total_mb`, `avail_mb`),
  `model_loaded`, `ffmpeg` (resolved binary path), `locked`, `rss_mb`.
- `POST /synth` — JSON body `{text, voice, speed, lang, steps}` (defaults: `voice` `M1`,
  `speed` `1.0`, `lang` `ko`, `steps` `10`) → `audio/wav` bytes synthesized with the open
  supertonic-3 TTS model (the `supertonic` package). Response headers include
  `X-Cpu-S`, `X-Chars` and `X-Elapsed`. `text` is required.
- `POST /render` — multipart form with `files` (a `.tar.gz` archive), `argv` (JSON list of
  commands; `ffmpeg` is replaced with the resolved ffmpeg binary) and `out_paths` (JSON list of
  paths to return) → `application/gzip` tar.gz containing the requested outputs. The last
  command's return code is sent in the `X-Rc` header, and `X-Cpu-S` holds the elapsed time.
  Archive members with absolute paths or `..` are rejected. Each command has a 1500 s timeout
  and temp files are cleaned up afterwards.

### Authentication

If the `WORKER_KEY` environment variable is set, every `/synth` and `/render` request must send
`X-Worker-Key: <key>` (otherwise `401`). When `WORKER_KEY` is empty the worker runs unlocked
and `/health` reports `"locked": false`.

### Environment variables

| Variable | Purpose |
|---|---|
| `WORKER_KEY` | Optional shared key required in the `X-Worker-Key` header |
| `SUPERTONIC_THREADS` | Intra-op threads for the TTS model (default `2`) |
| `CS_SSH_KEY_B64` | Base64-encoded SSH private key; when set, `start.sh` keeps an SSH reverse tunnel to the caller's host open (`-R 127.0.0.1:18080:127.0.0.1:8080` for the worker, `-R 127.0.0.1:12222:127.0.0.1:2222` for a shell) |
| `CS_VM_HOST` | SSH target for that reverse tunnel (optional; defaults to the value configured in `start.sh`) |
| `CS_SSH_PUB` | Optional public key appended to `~/.ssh/authorized_keys` so sshd accepts it |

If `CS_SSH_KEY_B64` is not set, `start.sh` falls back to a temporary Cloudflare quick tunnel
(`*.trycloudflare.com`) and records the public URL in `state.txt` on the `worker-state` branch.

## Quick start (Codespaces)

1. Open this repository in a GitHub Codespace (2+ vCPU).
2. On create, `.devcontainer` runs `scripts/setup.sh`: installs `ffmpeg` (and `fonts-noto-cjk`),
   `supertonic`, `fastapi`, `uvicorn[standard]`, `python-multipart`, `numpy`, `soundfile`,
   `imageio-ffmpeg` and `huggingface-hub`, then prefetches the `supertonic-3` model. It then
   kicks off `scripts/start.sh` in the background and records a short `setup-state.txt` on the
   `worker-setup` branch.
3. On start, `.devcontainer` pulls the latest `main` and runs `scripts/start.sh`: it starts
   `uvicorn worker:app` on `127.0.0.1:8080`, waits for `/health`, sets up sshd when `CS_SSH_PUB`
   is given, and connects the worker either through the SSH reverse tunnel or through a
   temporary Cloudflare tunnel. A diagnostic state file (environment variable *names* only,
   `/health` output, last log lines) is pushed to the `worker-state` branch.

## Run locally

```bash
pip install "fastapi>=0.110" "uvicorn[standard]>=0.27" "python-multipart>=0.0.9" \
  "supertonic>=1.3" numpy soundfile imageio-ffmpeg
# ffmpeg must be on PATH (or imageio-ffmpeg's bundled binary is used)
WORKER_KEY=change-me python3 -m uvicorn worker:app --host 127.0.0.1 --port 8080
```

```bash
curl http://127.0.0.1:8080/health

curl -X POST http://127.0.0.1:8080/synth \
  -H 'Content-Type: application/json' -H 'X-Worker-Key: change-me' \
  -d '{"text":"안녕하세요","voice":"M1","lang":"ko"}' --output out.wav
```

## Requirements

- Python 3.12 (the devcontainer image), `ffmpeg`
- Enough memory for the TTS model plus one ffmpeg job (a 2 vCPU / 8 GB Codespace is comfortable;
  a 1 GB VM is not)

## License

MIT — see [LICENSE](LICENSE).
