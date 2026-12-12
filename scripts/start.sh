#!/usr/bin/env bash
# codespace 가 시작될 때마다 워커·SSH·VM 역터널을 띄운다(재시작·재개 모두 커버).
#  - 워커:     127.0.0.1:8080 (uvicorn)
#  - 역터널:   오라클 VM 127.0.0.1:18080 → 이 컨테이너 8080   (TTS/렌더)
#              오라클 VM 127.0.0.1:12222 → 이 컨테이너 2222   (VM 에서 컨테이너 셸)
set -u
cd "$(dirname "$0")/.."
LOG=/tmp/gorics-worker.log

pkill -f "uvicorn worker:app" >/dev/null 2>&1 || true
pkill -f "ssh -N -T -R" >/dev/null 2>&1 || true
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

# ---- 컨테이너 SSH(VM → 컨테이너 셸) ----------------------------------------
if [ -n "${CS_SSH_PUB:-}" ]; then
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  grep -qF "$CS_SSH_PUB" ~/.ssh/authorized_keys 2>/dev/null || echo "$CS_SSH_PUB" >> ~/.ssh/authorized_keys
  chmod 600 ~/.ssh/authorized_keys
  (sudo -n /usr/sbin/service ssh start >/dev/null 2>&1 || sudo -n /usr/sbin/sshd >/dev/null 2>&1 || true)
fi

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
          -o BatchMode=yes -i /tmp/csw/id \
          -R 127.0.0.1:18080:127.0.0.1:8080 -R 127.0.0.1:12222:127.0.0.1:2222 "$0"
      echo "[start] reverse tunnel exited $? — retry in 10s"; sleep 10
    done' "$VM_HOST" > /tmp/cs-tunnel.log 2>&1 &
  echo "[start] reverse tunnel starting → $VM_HOST:18080 / :12222"
fi

sleep 2
tail -3 "$LOG" 2>/dev/null || true
