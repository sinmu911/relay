#!/data/data/com.termux/files/usr/bin/bash
set -u

URL="https://raw.githubusercontent.com/sinmu911/relay/main/tiktok/tiktok_adb.sh"
TARGET="${HOME}/tiktok_adb.sh"
TMP="${HOME}/.tiktok_adb.sh.tmp"

echo "[tiktok-sync] 자동 동기화 시작 (60초 간격)"
while true; do
  if curl -fsSL "${URL}?t=$(date +%s)" -o "${TMP}" 2>/dev/null; then
    if head -n1 "${TMP}" | grep -q '^#!' && bash -n "${TMP}" 2>/dev/null; then
      new_hash=$(sha256sum "${TMP}" | awk '{print $1}')
      old_hash=$([ -f "${TARGET}" ] && sha256sum "${TARGET}" | awk '{print $1}' || echo "")
      if [ "${new_hash}" != "${old_hash}" ]; then
        mv "${TMP}" "${TARGET}"
        chmod +x "${TARGET}"
        echo "[tiktok-sync] $(date '+%H:%M:%S') 새 버전 적용 (${new_hash:0:8})"
        if pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1; then
          bash "${TARGET}" stop >/dev/null 2>&1 || true
          sleep 1
          bash "${TARGET}" bg >/dev/null 2>&1 || true
          echo "[tiktok-sync] 백그라운드 재시작 완료"
        fi
      else
        rm -f "${TMP}"
      fi
    else
      rm -f "${TMP}"
    fi
  fi
  sleep 60
done
