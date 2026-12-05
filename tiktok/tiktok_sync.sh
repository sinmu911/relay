#!/usr/bin/env bash
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

file_hash() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

RAW_BASE="https://raw.githubusercontent.com/sinmu911/relay/main/tiktok"
ADB_URL="${RAW_BASE}/tiktok_adb.sh"
SYNC_URL="${RAW_BASE}/tiktok_sync.sh"
TARGET="${HOME}/tiktok_adb.sh"
SELF_PATH="${HOME}/tiktok_sync.sh"
TMP_ADB="${HOME}/.tiktok_adb.sh.tmp"
TMP_SYNC="${HOME}/.tiktok_sync.sh.tmp"
CMD_ID_FILE="${HOME}/.tiktok_cmd_id"
ENV_FILE="${HOME}/.tiktok_env"

[ -f "${ENV_FILE}" ] && . "${ENV_FILE}"

FB_TOKEN=""
FB_TOKEN_AT=0

refresh_fb_token() {
  [ -n "${FB_KEY:-}" ] && [ -n "${FB_EMAIL:-}" ] && [ -n "${FB_PASS:-}" ] || return 1
  local now
  now=$(date +%s)
  if [ -n "${FB_TOKEN}" ] && [ $((now - FB_TOKEN_AT)) -lt 2700 ]; then
    return 0
  fi
  local resp tok
  resp=$(curl -fsSL -X POST "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${FB_KEY}" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"${FB_EMAIL}\",\"password\":\"${FB_PASS}\",\"returnSecureToken\":true}" 2>/dev/null || true)
  tok=$(printf '%s' "${resp}" | python3 -c 'import sys,json; print(json.load(sys.stdin).get("idToken",""))' 2>/dev/null || true)
  if [ -n "${tok}" ]; then
    FB_TOKEN="${tok}"
    FB_TOKEN_AT="${now}"
    return 0
  fi
  return 1
}

poll_rtdb_command() {
  [ -n "${FB_DB:-}" ] || return 0
  refresh_fb_token || return 0
  local cmd_json parsed cid caction cstatus last_id out
  cmd_json=$(curl -fsSL "${FB_DB}/commands/tiktok.json?auth=${FB_TOKEN}" 2>/dev/null || true)
  [ -n "${cmd_json}" ] && [ "${cmd_json}" != "null" ] || return 0
  parsed=$(printf '%s' "${cmd_json}" | python3 -c 'import sys,json
d=json.load(sys.stdin) or {}
print(d.get("id",""), d.get("action",""), d.get("status",""), sep="\t")' 2>/dev/null || true)
  IFS=$'\t' read -r cid caction cstatus <<< "${parsed}"
  [ "${cstatus}" = "pending" ] && [ -n "${cid}" ] && [ -n "${caction}" ] || return 0
  last_id=$(cat "${CMD_ID_FILE}" 2>/dev/null || true)
  [ "${cid}" != "${last_id}" ] || return 0
  case "${caction}" in
    bg|restart|launch)
      if ! adb devices 2>/dev/null | grep -qE '[[:space:]]device$'; then
        bash "${TARGET}" connect >/dev/null 2>&1 || true
      fi
      if ! adb devices 2>/dev/null | grep -qE '[[:space:]]device$'; then
        echo "[tiktok-sync] $(date '+%H:%M:%S') ADB 미연결 기기라 원격 명령(${caction}) 건너뜀"
        return 0
      fi
      ;;
  esac
  printf '%s' "${cid}" > "${CMD_ID_FILE}"
  echo "[tiktok-sync] $(date '+%H:%M:%S') 원격 명령 수신: ${caction} (${cid})"
  out=""
  case "${caction}" in
    bg|restart)
      bash "${TARGET}" stop >/dev/null 2>&1 || true
      sleep 2
      bash "${TARGET}" bg >/dev/null 2>&1 || true
      out="restarted"
      ;;
    launch)
      bash "${TARGET}" stop >/dev/null 2>&1 || true
      sleep 2
      FORCE_LAUNCH=1 bash "${TARGET}" bg >/dev/null 2>&1 || true
      out="launched"
      ;;
    stop)
      bash "${TARGET}" stop >/dev/null 2>&1 || true
      out="stopped"
      ;;
    status)
      out=$(bash "${TARGET}" status 2>&1 | head -c 400 || true)
      ;;
  esac
  local payload
  payload=$(python3 -c 'import sys,json,time
print(json.dumps({"status":"done","handled_at":int(time.time()*1000),"output":sys.argv[1]}, ensure_ascii=False))' "${out}" 2>/dev/null || echo '{"status":"done"}')
  curl -fsSL -X PATCH "${FB_DB}/commands/tiktok.json?auth=${FB_TOKEN}" \
    -H "Content-Type: application/json" -d "${payload}" >/dev/null 2>&1 || true
}

echo "[tiktok-sync] 자동 동기화 + 원격 명령 워처 시작 (30초 간격)"
while true; do
  if curl -fsSL "${SYNC_URL}?t=$(date +%s)" -o "${TMP_SYNC}" 2>/dev/null; then
    if head -n1 "${TMP_SYNC}" | grep -q '^#!' && bash -n "${TMP_SYNC}" 2>/dev/null; then
      new_sync=$(file_hash "${TMP_SYNC}")
      old_sync=$([ -f "${SELF_PATH}" ] && file_hash "${SELF_PATH}" || echo "")
      if [ "${new_sync}" != "${old_sync}" ]; then
        mv "${TMP_SYNC}" "${SELF_PATH}"
        chmod +x "${SELF_PATH}"
        echo "[tiktok-sync] $(date '+%H:%M:%S') 워처 자체 업데이트 (${new_sync:0:8}) -> 재실행"
        exec bash "${SELF_PATH}"
      fi
    fi
    rm -f "${TMP_SYNC}"
  fi

  if curl -fsSL "${ADB_URL}?t=$(date +%s)" -o "${TMP_ADB}" 2>/dev/null; then
    if head -n1 "${TMP_ADB}" | grep -q '^#!' && bash -n "${TMP_ADB}" 2>/dev/null; then
      new_hash=$(file_hash "${TMP_ADB}")
      old_hash=$([ -f "${TARGET}" ] && file_hash "${TARGET}" || echo "")
      if [ "${new_hash}" != "${old_hash}" ]; then
        mv "${TMP_ADB}" "${TARGET}"
        chmod +x "${TARGET}"
        echo "[tiktok-sync] $(date '+%H:%M:%S') 새 버전 적용 (${new_hash:0:8})"
        if pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1; then
          bash "${TARGET}" stop >/dev/null 2>&1 || true
          sleep 2
          bash "${TARGET}" bg >/dev/null 2>&1 || true
          echo "[tiktok-sync] 백그라운드 재시작 완료"
        fi
      else
        rm -f "${TMP_ADB}"
      fi
    else
      rm -f "${TMP_ADB}"
    fi
  fi

  poll_rtdb_command
  sleep 30
done
