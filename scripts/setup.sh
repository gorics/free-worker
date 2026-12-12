#!/usr/bin/env bash
# 최초 1회(codespace 생성 시) 실행 — ffmpeg 와 TTS/렌더 의존성, Supertonic 모델을 미리 받아 둔다.
set -u
cd /workspaces/free-worker 2>/dev/null || cd "$(dirname "$0")/.."
echo "[setup] start $(date -u +%FT%TZ)"

if ! command -v ffmpeg >/dev/null 2>&1; then
  (sudo -n apt-get update -qq && sudo -n apt-get install -y -qq ffmpeg fonts-noto-cjk) \
    || echo "[setup] apt ffmpeg 실패"
fi

python3 -m pip install --quiet --upgrade pip || true
python3 -m pip install --quiet --break-system-packages "supertonic>=1.3" "fastapi>=0.110" \
  "uvicorn[standard]>=0.27" "python-multipart>=0.0.9" numpy soundfile imageio-ffmpeg huggingface-hub \
  || python3 -m pip install --quiet "supertonic>=1.3" "fastapi>=0.110" "uvicorn[standard]>=0.27" \
     "python-multipart>=0.0.9" numpy soundfile imageio-ffmpeg huggingface-hub || echo "[setup] pip 실패"

python3 - <<'PY' || echo "[setup] model prefetch 실패(첫 요청 때 받는다)"
from supertonic import TTS
m = TTS(model="supertonic-3", intra_op_num_threads=2, inter_op_num_threads=1)
print("[setup] model ready")
PY

{
  echo "date: $(date -u +%FT%TZ)"
  echo "--- pip ---"
  python3 -c 'import supertonic, fastapi, uvicorn; print("imports ok")' 2>&1 | tail -3
  echo "--- ffmpeg ---"
  which ffmpeg || echo none
  echo "--- setup done ---"
} > /tmp/setup-state.txt 2>&1
cp /tmp/setup-state.txt setup-state.txt 2>/dev/null || true
git checkout -q -B worker-setup 2>/dev/null || true
git add setup-state.txt 2>/dev/null
git -c user.email=worker@gorics.local -c user.name=gorics-worker commit -q -m "setup state" 2>/dev/null || true
git push -q -f origin worker-setup 2>&1 | tail -3

echo "[setup] done $(date -u +%FT%TZ)"

# postStart 훅이 실행되지 않는 codespace(API 로 만든 것)에서도 워커가 뜨도록 postCreate 에서 직접 띄운다.
(setsid nohup bash scripts/start.sh --pulled > /tmp/start-boot.log 2>&1 &)
sleep 2
echo "[setup] worker boot requested"
