#!/usr/bin/env bash
# 1229b: 30초 워처가 네트워크·ADB 멈춤으로 영영 멈추지 않게 모든 curl/외부 명령에 타임아웃을 건다.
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

# ---- Firebase 토큰 캐시 -------------------------------------------------------
#  signInWithPassword 는 계정 쿼터(시간당/일일)를 잡아먹어서 30초 워처에서는 쓰지 않는다.
#  받아 둔 idToken 을 파일에 캐시해 50~55분 재사용하고,
#  만료가 가까우면 refresh_token 으로 securetoken 에서 갱신한다.
#  (비밀번호 로그인은 캐시도 refresh_token 도 없을 때만 1회)
FB_TOKEN_FILE="${FB_TOKEN_FILE:-${HOME}/.tiktok_fb_token.json}"
FB_TOKEN_MARGIN="${FB_TOKEN_MARGIN:-300}"
FB_GET_BODY=""

fb_json_field() { # fb_json_field <json> <key> — 응답 JSON 한 필드
  python3 - "$1" "$2" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
v = d.get(sys.argv[2])
print("" if v is None else v)
PY
}

fb_cache_field() { # fb_cache_field <key> — 캐시 파일의 문자열 필드
  [ -r "${FB_TOKEN_FILE}" ] || return 1
  python3 - "$FB_TOKEN_FILE" "$1" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
v = d.get(sys.argv[2])
print("" if v is None else v)
PY
}

fb_cache_use() { # fb_cache_use — 아직 살아 있는 idToken 만 출력
  [ -r "${FB_TOKEN_FILE}" ] || return 1
  python3 - "$FB_TOKEN_FILE" "$FB_TOKEN_MARGIN" <<'PY' 2>/dev/null
import json, sys, time
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
tok = (d.get("idToken") or "").strip()
try:
    exp = float(d.get("expires_at") or 0)
except (TypeError, ValueError):
    exp = 0
if tok and exp - float(sys.argv[2]) > time.time():
    print(tok)
    sys.exit(0)
sys.exit(1)
PY
}

fb_cache_save() { # fb_cache_save <json> <idkey> <refreshkey> <expkey> [fallback_refresh]
  python3 - "${1}" "${2}" "${3}" "${4}" "$FB_TOKEN_FILE" "${5:-}" <<'PY' 2>/dev/null
import json, os, sys, time
raw, idk, rtk, expk, path, fallback = sys.argv[1:7]
try:
    d = json.loads(raw)
except Exception:
    sys.exit(1)
tok = d.get(idk) or ""
if not tok:
    sys.exit(1)
try:
    exp = int(d.get(expk) or 3600)
except (TypeError, ValueError):
    exp = 3600
cache = {"idToken": tok, "refreshToken": d.get(rtk) or fallback, "expires_at": time.time() + exp}
tmp = path + ".tmp"
try:
    d0 = os.path.dirname(path)
    if d0 and not os.path.isdir(d0):
        os.makedirs(d0)
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cache, f)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
except OSError:
    sys.exit(1)
PY
}

fb_token_invalidate() { # idToken 만 버리고 refreshToken 은 남긴다 (401 대응)
  FB_TOKEN=""; FB_TOKEN_AT=0
  local rtk
  rtk=$(fb_cache_field refreshToken 2>/dev/null || true)
  [ -n "${rtk}" ] || return 0
  python3 - "$rtk" "$FB_TOKEN_FILE" <<'PY' 2>/dev/null
import json, os, sys
rtk, path = sys.argv[1], sys.argv[2]
tmp = path + ".tmp"
try:
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"idToken": "", "refreshToken": rtk, "expires_at": 0}, f)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
except OSError:
    sys.exit(1)
PY
  return 0
}

refresh_fb_token() {
  [ -n "${FB_KEY:-}" ] && [ -n "${FB_EMAIL:-}" ] && [ -n "${FB_PASS:-}" ] || return 1
  local now tok resp cached rtk
  now=$(date +%s)

  # 1) 메모리 토큰 재사용
  if [ -n "${FB_TOKEN}" ] && [ $((now - FB_TOKEN_AT)) -lt 3000 ]; then
    return 0
  fi

  # 2) 파일 캐시 재사용 (워처 재시작도 그대로)
  cached=$(fb_cache_use 2>/dev/null || true)
  if [ -n "${cached}" ]; then
    FB_TOKEN="${cached}"; FB_TOKEN_AT="${now}"; return 0
  fi

  # 3) refresh_token 갱신 — signInWithPassword 쿼터를 쓰지 않는다
  rtk=$(fb_cache_field refreshToken 2>/dev/null || true)
  if [ -n "${rtk}" ]; then
    resp=$(curl -s --connect-timeout 5 --max-time 15 -X POST "https://securetoken.googleapis.com/v1/token?key=${FB_KEY}" \
      -H "Content-Type: application/x-www-form-urlencoded" \
      --data-urlencode "grant_type=refresh_token" \
      --data-urlencode "refresh_token=${rtk}" 2>/dev/null || true)
    tok=$(fb_json_field "${resp}" id_token || true)
    if [ -n "${tok}" ]; then
      fb_cache_save "${resp}" id_token refresh_token expires_in "${rtk}" || true
      FB_TOKEN="${tok}"; FB_TOKEN_AT="${now}"; return 0
    fi
  fi

  # 4) 캐시·refresh 둘 다 없을 때만 비밀번호 로그인
  resp=$(curl -s --connect-timeout 5 --max-time 15 -X POST "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${FB_KEY}" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"${FB_EMAIL}\",\"password\":\"${FB_PASS}\",\"returnSecureToken\":true}" 2>/dev/null || true)
  tok=$(fb_json_field "${resp}" idToken || true)
  if [ -n "${tok}" ]; then
    fb_cache_save "${resp}" idToken refreshToken expiresIn || true
    FB_TOKEN="${tok}"; FB_TOKEN_AT="${now}"; return 0
  fi
  return 1
}

fb_rtdb_get() { # fb_rtdb_get <path> → FB_GET_BODY (401/403 이면 갱신 후 1회 재시도)
  local path out code body try
  path="$1"
  FB_GET_BODY=""
  for try in 1 2; do
    out=$(curl -sSL --connect-timeout 5 --max-time 15 -w '\n%{http_code}' "${FB_DB}/${path}.json?auth=${FB_TOKEN}" 2>/dev/null || true)
    code=$(printf '%s' "${out}" | tail -n1)
    body=$(printf '%s' "${out}" | sed '$d')
    case "${code}" in
      200) FB_GET_BODY="${body}"; return 0 ;;
      401|403)
        [ "${try}" = "1" ] || return 1
        fb_token_invalidate
        refresh_fb_token || return 1
        ;;
      *) return 1 ;;
    esac
  done
  return 1
}

fb_rtdb_patch() { # fb_rtdb_patch <path> <json>
  local path payload code try
  path="$1"; payload="$2"
  for try in 1 2; do
    code=$(curl -sS --connect-timeout 5 --max-time 15 -o /dev/null -w '%{http_code}' -X PATCH \
      "${FB_DB}/${path}.json?auth=${FB_TOKEN}" \
      -H "Content-Type: application/json" -d "${payload}" 2>/dev/null || true)
    case "${code}" in
      200) return 0 ;;
      401|403)
        [ "${try}" = "1" ] || return 1
        fb_token_invalidate
        refresh_fb_token || return 1
        ;;
      *) return 1 ;;
    esac
  done
  return 1
}

poll_rtdb_command() {
  [ -n "${FB_DB:-}" ] || return 0
  refresh_fb_token || return 0
  local cmd_json parsed cid caction cstatus last_id out
  fb_rtdb_get "commands/tiktok" || return 0
  cmd_json="${FB_GET_BODY}"
  [ -n "${cmd_json}" ] && [ "${cmd_json}" != "null" ] || return 0
  parsed=$(printf '%s' "${cmd_json}" | python3 -c 'import sys,json
d=json.load(sys.stdin) or {}
print(d.get("id",""), d.get("action",""), d.get("status",""), sep="\t")' 2>/dev/null || true)
  IFS=$'\t' read -r cid caction cstatus <<< "${parsed}"
  [ "${cstatus}" = "pending" ] && [ -n "${cid}" ] && [ -n "${caction}" ] || return 0
  last_id=$(cat "${CMD_ID_FILE}" 2>/dev/null || true)
  [ "${cid}" != "${last_id}" ] || return 0
  case "${caction}" in
    bg|restart|update|launch|screen|adb|launch_app|stop_app|probe)
      if ! adb devices 2>/dev/null | grep -qE '[[:space:]]device$'; then
        bash "${TARGET}" connect >/dev/null 2>&1 || true
      fi
      if ! adb devices 2>/dev/null | grep -qE '[[:space:]]device$'; then
        echo "[tiktok-sync] $(date '+%H:%M:%S') ADB 미연결 기기라 원격 명령(${caction}) 건너뜀"
        return 0
      fi
      ;;
  esac
  local cargs
  cargs=$(printf '%s' "${cmd_json}" | python3 -c 'import sys,json; d=json.load(sys.stdin) or {}; print(d.get("args",""))' 2>/dev/null || true)
  printf '%s' "${cid}" > "${CMD_ID_FILE}"
  echo "[tiktok-sync] $(date '+%H:%M:%S') 원격 명령 수신: ${caction} (${cid})"
  out=""
  case "${caction}" in
    bg|restart|update)
      bash "${TARGET}" stop >/dev/null 2>&1 || true
      for _ in 1 2 3 4 5 6 7 8; do [ -d "${HOME}/.tiktok_adb/lock" ] || pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1 || break; sleep 1; done
      bash "${TARGET}" bg >/dev/null 2>&1 || true
      # update = 위 루프에서 받아 둔 최신 main 을 그대로 적용하고 재시작한 것으로 본다
      if [ "${caction}" = "update" ]; then out="updated"; else out="restarted"; fi
      ;;
    launch)
      bash "${TARGET}" stop >/dev/null 2>&1 || true
      for _ in 1 2 3 4 5 6 7 8; do [ -d "${HOME}/.tiktok_adb/lock" ] || pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1 || break; sleep 1; done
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
    screen)
      out=$(python3 - "${FB_DB}/images/tiktok_live.json?auth=${FB_TOKEN}" "${cid}" <<'PY' 2>&1 || true
import base64, json, os, struct, subprocess, sys, time, zlib, urllib.request
url, cid = sys.argv[1], sys.argv[2]
raw_p = os.path.expanduser("~/.tiktok_adb/remote_sc.raw")
os.makedirs(os.path.dirname(raw_p), exist_ok=True)
subprocess.run(["adb", "shell", "screencap", "/data/local/tmp/remote_sc.raw"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=25)
subprocess.run(["adb", "pull", "/data/local/tmp/remote_sc.raw", raw_p], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
with open(raw_p, "rb") as f:
    w, h, _ = struct.unpack("<III", f.read(12))
    data = f.read(w * h * 4)
step = 3 if w >= 900 else 2
nw, nh = w // step, h // step
rows = bytearray()
for y in range(0, nh * step, step):
    rows.append(0)
    base = y * w * 4
    for x in range(0, nw * step, step):
        off = base + x * 4
        rows.extend(data[off:off+3])
def chunk(t, p):
    c = t + p
    return struct.pack(">I", len(p)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", nw, nh, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b"")
b64 = base64.b64encode(png).decode("ascii")
fg = subprocess.run("adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp'", shell=True, capture_output=True, text=True, timeout=10).stdout.strip()
payload = json.dumps({"png_b64": b64, "sid": cid, "info": f"remote_screen {nw}x{nh} {fg[:80]}", "ts": int(time.time()*1000)}).encode()
urllib.request.urlopen(urllib.request.Request(url, data=payload, method="PUT", headers={"Content-Type": "application/json"}), timeout=12).read()
print(f"screen_ok {nw}x{nh} b64={len(b64)}")
PY
)
      ;;
    launch_app)
      out=$(adb shell monkey -p "${cargs}" -c android.intent.category.LAUNCHER 1 2>&1 | head -c 300 || true)
      ;;
    stop_app)
      out=$(adb shell am force-stop "${cargs}" 2>&1 | head -c 300 || true)
      [ -z "${out}" ] && out="stopped:${cargs}"
      ;;
    adb)
      case "${cargs}" in
        "shell "*|"devices"|"devices -l")
          out=$(adb ${cargs} 2>&1 | head -c 800 || true)
          ;;
        *)
          out="rejected_adb_args"
          ;;
      esac
      ;;
    probe)
      out=$(bash "${TARGET}" probe ${cargs} 2>&1 | head -c 2500 || true)
      ;;
  esac
  local payload
  payload=$(python3 -c 'import sys,json,time
print(json.dumps({"status":"done","handled_at":int(time.time()*1000),"output":sys.argv[1]}, ensure_ascii=False))' "${out}" 2>/dev/null || echo '{"status":"done"}')
  fb_rtdb_patch "commands/tiktok" "${payload}" || true
}

echo "[tiktok-sync] 자동 동기화 + 원격 명령 워처 시작 (30초 간격)"
while true; do
  if curl -fsSL --connect-timeout 5 --max-time 30 "${SYNC_URL}?t=$(date +%s)" -o "${TMP_SYNC}" 2>/dev/null; then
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

  if curl -fsSL --connect-timeout 5 --max-time 30 "${ADB_URL}?t=$(date +%s)" -o "${TMP_ADB}" 2>/dev/null; then
    if head -n1 "${TMP_ADB}" | grep -q '^#!' && bash -n "${TMP_ADB}" 2>/dev/null; then
      new_hash=$(file_hash "${TMP_ADB}")
      old_hash=$([ -f "${TARGET}" ] && file_hash "${TARGET}" || echo "")
      if [ "${new_hash}" != "${old_hash}" ]; then
        mv "${TMP_ADB}" "${TARGET}"
        chmod +x "${TARGET}"
        echo "[tiktok-sync] $(date '+%H:%M:%S') 새 버전 적용 (${new_hash:0:8})"
        if pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1; then
          bash "${TARGET}" stop >/dev/null 2>&1 || true
          for _ in 1 2 3 4 5 6 7 8; do [ -d "${HOME}/.tiktok_adb/lock" ] || pgrep -f "tiktok_adb\.sh" >/dev/null 2>&1 || break; sleep 1; done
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
  sleep 10
done
