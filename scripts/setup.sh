#!/usr/bin/env bash
# 최초 1회(codespace 생성 시) 실행 — ffmpeg 와 TTS/렌더 의존성, Supertonic 모델을 미리 받아 둔다.
set -u
echo "[setup] start $(date -u +%FT%TZ)"

if ! command -v ffmpeg >/dev/null 2>&1; then
  (sudo -n apt-get update -qq && sudo -n apt-get install -y -qq ffmpeg fonts-noto-cjk) \
    || sudo -n apt-get install -y -qq ffmpeg || echo "[setup] apt ffmpeg 실패 — imageio-ffmpeg 로 대체"
fi

python3 -m pip install --quiet --upgrade pip
python3 -m pip install --quiet "supertonic>=1.3" "fastapi>=0.110" "uvicorn[standard]>=0.27" \
  "python-multipart>=0.0.9" numpy soundfile imageio-ffmpeg huggingface-hub

# 모델 가중치(약 386MB)를 미리 받아 캐시에 둔다 — 첫 합성 지연을 없앤다.
python3 - <<'PY' || echo "[setup] model prefetch 실패(첫 요청 때 받는다)"
import os
from supertonic import TTS
m = TTS(model="supertonic-3", intra_op_num_threads=2, inter_op_num_threads=1)
print("[setup] model ready", os.path.exists(os.path.expanduser("~/.cache/huggingface")))
PY

echo "[setup] done $(date -u +%FT%TZ)"
