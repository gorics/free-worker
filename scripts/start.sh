#!/usr/bin/env bash
# codespace 가 시작될 때마다 워커와 VM 역터널을 띄운다(재시작·재개 모두 커버).
#  - 워커: 127.0.0.1:8080 (uvicorn)
#  - 역터널: 오라클 VM 의 127.0.0.1:18080 → 이 컨테이너의 8080
#    (codespace 포트 공개 여부·PAT 없이도 VM 이 곧바로 TTS 를 보낼 수 있다)
set -u
cd "$(dirname "$0")/.."
LOG=/tmp/gorics-worker.log

pkill -f "uvicorn worker:app" >/dev/null 2>&1 || true
pkill -f "ssh -N -R" >/dev/null 2>&1 || true
sleep 1

setsid nohup python3 -m uvicorn worker:app --host 127.0.0.1 --port 8080 \
  --log-level warning > "$LOG" 2>&1 &

for i in $(seq 1 40); do
  if curl -fsS -m 2 http://127.0.0.1:8080/health >/dev/null 2>&1; then
    echo "[start] worker up after ${i}s"
    break
  fi
  sleep 1
done

# ---- VM 역터널 -------------------------------------------------------------
if [ -n "${CS_SSH_KEY_B64:-}" ]; then
  mkdir -p /tmp/csw && chmod 700 /tmp/csw
  printf '%s' "$CS_SSH_KEY_B64" | base64 -d > /tmp/csw/id 2>/dev/null
  chmod 600 /tmp/csw/id
  VM_HOST="${CS_VM_HOST:-ubuntu@129.225.198.98}"
  setsid nohup bash -c '
    while true; do
      ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
          -o ServerAliveCountMax=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
          -o BatchMode=yes -i /tmp/csw/id -R 127.0.0.1:18080:127.0.0.1:8080 "$0"
      echo "[start] reverse tunnel exited $? — retry in 10s"; sleep 10
    done' "$VM_HOST" > /tmp/cs-tunnel.log 2>&1 &
  echo "[start] reverse tunnel starting → $VM_HOST:18080"
fi

sleep 2
tail -3 "$LOG" 2>/dev/null || true
