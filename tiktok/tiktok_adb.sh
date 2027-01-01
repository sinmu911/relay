#!/usr/bin/env bash
# =============================================================================
#  틱톡 라이트 자동화 (Termux + 무선 ADB)   version ADB-V1   2026-12-04
#  - 무선 ADB 호스트(IP) 자동 감지: 127.0.0.1 고정 대신 폰의 Wi-Fi IP 사용
#    (우선순위: 환경변수 ADB_HOST > ~/.tiktok_adb/config 의 HOST= > 자동 감지)
#  - 단일 실행 락 / 무한 스와이프(20초) / 플레이스토어·외부앱 자동 복귀
#  - 20분마다 '포인트 받기' 수령 (uiautomator XML 로 글씨 찾아 클릭)
#  - Firebase /macro_logs 원격 로그 (version=ADB-V1)
#  - 사용자가 다른 앱을 열면 일시 정지 후 자동 재개
#
#  ※ 이 파일에는 비서실 Firebase 로그인 정보가 들어 있습니다.
#    공개 저장소나 외부에 그대로 올리지 마세요.
#
#  사용법 요약
#    bash tiktok_adb.sh setup      # 패키지 설치 + 페어링 + 연결 (처음 한 번)
#    bash tiktok_adb.sh connect    # 재부팅/포트 변경 뒤 다시 연결
#    bash tiktok_adb.sh start      # 자동화 시작 (백그라운드 아님, 화면 점유)
#    bash tiktok_adb.sh once       # 리워드 1회만 받고 종료 (동작 확인용)
#    bash tiktok_adb.sh status     # 실행 상태/누적 수치
#    bash tiktok_adb.sh stop       # 중지
#    bash tiktok_adb.sh logs       # 최근 로그 30줄
#    bash tiktok_adb.sh host       # 감지된 폰 IP·포트 확인
#    bash tiktok_adb.sh selftest   # 기기 없이 파싱·락·로그 자체 점검
#    ADB_HOST=192.168.0.12 bash tiktok_adb.sh connect   # IP 직접 지정
# =============================================================================
set -o pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

APP_VER="ADB-V1"
SELF="$(basename "$0")"
SCRIPT_PATH="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$SELF"

# ---------------------------------------------------------------- 사용자 설정
PKG="${PKG:-com.ss.android.ugc.tiktok.lite}"

STATE_DIR="${STATE_DIR:-$HOME/.tiktok_adb}"
RUN_LOG_DIR="$STATE_DIR"
STOP_FILE="$STATE_DIR/stop"
PAUSE_FILE="$STATE_DIR/pause"
LOCK_DIR="$STATE_DIR/lock"
STATE_FILE="$STATE_DIR/state"
CFG_FILE="$STATE_DIR/config"

SWIPE_WAIT="${SWIPE_WAIT:-20}"            # 영상 1편당 대기(초) — 20초
REWARD_INTERVAL="${REWARD_INTERVAL:-1200}" # 20분마다 포인트 받기
DAILY_REWARD_MAX="${DAILY_REWARD_MAX:-10}" # 하루 20분 리워드 최대 횟수 (앱 카드 '현재 N/10번' 기준)
DAILY_CHECKIN="${DAILY_CHECKIN:-1}"        # 하루 1회 출석체크 (1=사용, 0=끔)
DAILY_RESERVE="${DAILY_RESERVE:-1}"        # 하루 1회 내일 리워드 미리 예약 (1=사용, 0=끔)
DAILY_AD_MAX="${DAILY_AD_MAX:-40}"         # 하루 매일 광고 최대 횟수
DAILY_DONE_STOP="${DAILY_DONE_STOP:-0}"    # 일일 목표 완료 후 1=종료, 0=다음 날까지 대기
IDLE_COLLECT="${IDLE_COLLECT:-1}"         # 목표 완료 뒤에도 10분마다 앱 카운터를 다시 읽어 새 리워드 수집
SEARCH_MISSION="${SEARCH_MISSION:-1}"     # 하루 '검색 6회' 미션 (1=사용, 0=끔)
SEARCH_WORD="${SEARCH_WORD:-travel}"       # 검색 미션에 넣을 영문 키워드
BONUS_AD_MODE="${BONUS_AD_MODE:-1}"       # '광고 보면 추가 보상' 시간당 1회 (1=사용, 0=끔)
REWARD_RETRY="${REWARD_RETRY:-180}"        # 아직 안 열렸을 때 재시도 간격
REWARD_PAGE_RETRY="${REWARD_PAGE_RETRY:-300}" # 리워드 화면 진입 실패 시
AD_COOLDOWN_RETRY="${AD_COOLDOWN_RETRY:-25}" # 광고 버튼 없음/쿨다운 시 재시도 간격
BAD_CARD_SEC="${BAD_CARD_SEC:-3600}"        # '광고 아님' 확인 자리 기억 유지(초)
LIVE_CARD_SEC="${LIVE_CARD_SEC:-3600}"      # 라이브 카드 자리(live_card_y) 유지(초) — 1229b: 만료 없는 절대 y 기억이 5시간 뒤 다른 레이아웃 2508을 막았다
BAD_WRONG_SLOT_SEC="${BAD_WRONG_SLOT_SEC:-28800}" # 검색 화면 오탭(같은 스크롤 구역) 차단 유지(초) 4h→8h — 1227a/1229a
AD_FALLBACK_BASE_SEC="${AD_FALLBACK_BASE_SEC:-600}" # 광고 탐색 실패 쿨다운 첫 단계(초) — 1227a 600→1200→1800
AD_FALLBACK_MAX_SEC="${AD_FALLBACK_MAX_SEC:-1800}"  # 광고 탐색 실패 쿨다운 상한(초)
AD_NO_SLOT_RESEEK_MAX="${AD_NO_SLOT_RESEEK_MAX:-5}" # AD_BLIND_NO_SLOT 재진입·재스캔 상한 연속 수 — 1227a
POINTS_BAL_LOG="${POINTS_BAL_LOG:-1}"       # 리워드 화면 포인트 잔액을 읽어 POINTS_BALANCE 로그로 남김 — 1228a
POINTS_LOG_EVERY="${POINTS_LOG_EVERY:-3600}" # 잔액 변화가 없어도 이 간격(초)마다 한 번은 기록 — 1228a
STATS_EVERY="${STATS_EVERY:-1800}"         # 경량 효율 요약 STATS 로그 간격(초) — 1229b
UI_RETRY_GAP="${UI_RETRY_GAP:-25}"         # UI 덤프 실패 직후 같은 화면 재시도 최소 간격(초) — 1229b
ADB_TIMEOUT="${ADB_TIMEOUT:-45}"           # adb 호출 1회 상한(초, timeout 있을 때만) — 1229b
GUARD_EVERY="${GUARD_EVERY:-3}"            # 몇 편마다 화면 상태 점검(XML)
USER_GRACE="${USER_GRACE:-8}"              # 다른 앱으로 나갔을 때 지켜보는 시간(초)
PICKLE_IDLE_RESUME="${PICKLE_IDLE_RESUME:-0}" # 0=피클 앱 사용 중 자동 복귀 안 함(홈으로 나가면 재개)
AD_MODE="${AD_MODE:-on}"                   # on | once | off (매일 광고 시청)
AD_PRIORITY="${AD_PRIORITY:-1}"            # 0=영상 120분 완료 후 매일 광고 40회, 1=매일 광고 우선
AD_PER_CYCLE="${AD_PER_CYCLE:-2}"          # AD_PRIORITY=0일 때 사이클당 광고 시도 횟수
AD_WATCH="${AD_WATCH:-42}"                 # 광고 시청 대기(초) — 30초 광고 + 로딩/보상확정 여유
WAKE="${WAKE:-1}"                          # 화면 꺼져 있으면 깨우기
STAY_AWAKE="${STAY_AWAKE:-1}"              # 실행 중 충전 중 화면 유지(종료 시 원복)
HEARTBEAT="${HEARTBEAT:-300}"              # 원격 하트비트 간격(초)
REPLACE_DUP="${REPLACE_DUP:-1}"            # 중복 실행 자동 정리
MAX_SWIPES="${MAX_SWIPES:-0}"              # 0=무한
RUN_MINUTES="${RUN_MINUTES:-0}"            # 0=무한

ADB_BIN="${ADB_BIN:-adb}"
DRY_RUN="${DRY_RUN:-0}"
DEBUG="${DEBUG:-0}"
TIMEOUT_BIN="$(command -v timeout 2>/dev/null || true)"

# 위 값은 비어 있을 수 있다 (solve: resolve_adb_host 참고)
ADB_HOST="${ADB_HOST:-}"
ADB_HOST_SRC=""
ADB_TARGET=""
ANDROID_SERIAL_SET=0     # 우리가 ANDROID_SERIAL 을 걸었는지

# 비서실 Firebase (기존 매크로와 동일 계정/노드)
[ -f "${HOME}/.tiktok_env" ] && . "${HOME}/.tiktok_env"
FB_DB="${FB_DB:-}"
FB_KEY="${FB_KEY:-}"
FB_EMAIL="${FB_EMAIL:-}"
FB_PASS="${FB_PASS:-}"
FB_ON="${FB_ON:-1}"
FB_NODE="macro_logs"

# 광고/스토어성 외부앱 — 보이면 즉시 틱톡으로 복귀
AD_PKGS="${AD_PKGS:-com.android.vending com.android.chrome com.sec.android.app.sbrowser com.google.android.gms com.sec.android.app.samsungapps com.samsung.sec.android.prd com.android.browser com.opera.browser com.brave.browser}"

# 리워드 화면 판정 키워드 (V10.13~V10.15에서 검증된 것)
REWARD_KEYS=(
  "20분마다 리워드" "20분마다 찾아오는" "타임 혜택" "영상 시청시" "영상 시청하고"
  "매일 광고" "정규 리워드" "보유 포인트" "내일 리워드" "연속 출석"
  "보는 재미를" "데일리 게시물" "초대 코드" "60회 입력" "좋아요 누르고"
  "캔디 선택하기" "5분 동안 시청" "매일 6회 검색" "숏폼 드라마" "달밤의 야시장"
)

# ---------------------------------------------------------------- 공통 유틸
now_s() { date +%s; }
now_ms() {
  local v
  v=$(date +%s%3N 2>/dev/null || true)
  case "$v" in *N*|"") echo $(( $(now_s) * 1000 )) ;; *) echo "$v" ;; esac
}
rnd() { # rnd min max
  local lo="$1" hi="$2"
  echo $(( lo + (RANDOM % (hi - lo + 1)) ))
}
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/ /g' -e 's/"/'"'"'/g' -e 's/\t/ /g' -e 's/\r/ /g' | tr -d '\n'
}
utc_off() { date '+%m-%d %H:%M:%S'; }

# awk 는 Termux 기본에 없을 수 있어 실제로 도는 것을 고른다
pick_awk() {
  local c
  for c in awk gawk mawk; do
    if command -v "$c" >/dev/null 2>&1 && "$c" 'BEGIN{exit 0}' 2>/dev/null; then
      printf '%s' "$c"; return 0
    fi
  done
  if command -v busybox >/dev/null 2>&1 && busybox awk 'BEGIN{exit 0}' 2>/dev/null; then
    printf 'busybox awk'; return 0
  fi
  return 1
}
AWK="${AWK:-$(pick_awk || true)}"

SID="$(date '+%m%d-%H%M%S')"
SWIPES=0; REWARDS=0; CYCLES=0; BOUNCES=0; PAUSES=0
FB_TOKEN=""; FB_TOKEN_TS=0; FB_BACKOFF=0
START_TS=$(now_s)
PHASE="boot"
ORIG_STAYON=""

log() { # log LEVEL MESSAGE...
  local lvl="$1"; shift
  local line
  line="$(utc_off) [$lvl] $*"
  printf '%s\n' "$line"
  [ -n "${RUN_LOG:-}" ] && printf '%s\n' "$line" >>"$RUN_LOG" 2>/dev/null
  return 0
}
dbg() { [ "$DEBUG" = "1" ] && log DBG "$@"; return 0; }

save_state() { # 실행 중 상태를 파일로 (status 명령용)
  {
    printf 'PID=%s\n' "$$"
    printf 'SID=%s\n' "$SID"
    printf 'VER=%s\n' "$APP_VER"
    printf 'START=%s\n' "$START_TS"
    printf 'PHASE=%s\n' "$PHASE"
    printf 'SWIPES=%s\n' "$SWIPES"
    printf 'REWARDS=%s\n' "$REWARDS"
    printf 'CYCLES=%s\n' "$CYCLES"
    printf 'BOUNCES=%s\n' "$BOUNCES"
    printf 'PAUSES=%s\n' "$PAUSES"
    printf 'CHECKIN_DONE=%s\n' "$CHECKIN_DONE"
    printf 'REWARDS_TODAY=%s\n' "$REWARDS_TODAY"
    printf 'AD_STATS=%s\n' "ad_start=$AD_TRIES ad_done=$AD_OKS wrong_slot=$WRONG_SLOT_CNT not_ad=$NOT_AD_CNT no_start=$NO_START_CNT no_slot=$NO_SLOT_CNT fallback=$FALLBACK_CNT ret_fail=$RETURN_FAIL_CNT last_cycle=${LAST_CYCLE_SEC}s"
    printf 'UPDATED=%s\n' "$(now_s)"
  } >"$STATE_FILE.tmp" 2>/dev/null && mv -f "$STATE_FILE.tmp" "$STATE_FILE" 2>/dev/null
  return 0
}
set_phase() { PHASE="$1"; save_state; }

DAILY_DATE=""
CHECKIN_DONE=0
RESERVE_DONE=0
REWARDS_TODAY=0
ADS_TODAY=0
SEARCH_DONE=0
LIKE_DONE=0
REWARD_APP_MAX=0        # 앱 카드가 알려준 하루 20분 리워드 상한 (예: 10)
AD_FULL_APP=0           # 앱 카드가 40/40 이라고 한 상태
DAILY_PROBE=0           # 목표 완료 대기 중 재확인 플래그
LAST_BLIND_REW_TS=0
MIDNIGHT_APP_RESET=0    # 자정 넘어 날짜 바뀔 때 틱톡 앱 완전 종료 후 재실행 플래그
POINTS_DAY_START=""     # 당일 최초로 읽은 포인트 잔액 (daily 파일 POINTS_DAY_START) — 1228a
POINTS_LAST=""          # 최근에 읽은 포인트 잔액 (daily 파일 POINTS_LAST)
POINTS_UNIT=""          # 잔액 단위 P | KRW
# ── 경량 효율 카운터 (1229b, 이번 실행 누적) ──
AD_TRIES=0              # AD_START 수 (광고 시청 시작)
AD_OKS=0                # AD_DONE 수 (광고 완료)
WRONG_SLOT_CNT=0        # AD_BLIND_WRONG_SLOT (검색 오탭)
NOT_AD_CNT=0            # AD_BLIND_NOT_AD (광고 아님 후보)
NO_START_CNT=0          # AD_BLIND_NO_START (후보 모두 미시작)
NO_SLOT_CNT=0           # AD_BLIND_NO_SLOT (후보 없음)
FALLBACK_CNT=0          # AD_FEED_FALLBACK (피드 폴백)
RETURN_FAIL_CNT=0       # AD_RETURN_FAIL (복귀 실패)
LAST_CYCLE_SEC=0        # 직전 reward_flow 소요(초)
CYCLE_FLOW_SUM=0        # reward_flow 소요 합(초)
CYCLE_FLOW_N=0          # reward_flow 횟수
LAST_STATS_TS=0         # 마지막 STATS 로그 시각
UI_LAST_FAIL_TS=0       # 마지막 UI 덤프 실패 시각 (1229b)
UI_LAST_OK_TS=0         # 마지막 UI 덤프 성공 시각 (1229b)

load_daily() {
  local today f prev_date
  today=$(date '+%Y%m%d')
  f="$STATE_DIR/daily_$today"
  prev_date="$DAILY_DATE"
  if [ "$DAILY_DATE" != "$today" ]; then
    DAILY_DATE="$today"
    CHECKIN_DONE=0
    RESERVE_DONE=0
    REWARDS_TODAY=0
    ADS_TODAY=0
    SEARCH_DONE=0
    LIKE_DONE=0
    POINTS_DAY_START=""
    POINTS_LAST=""
    POINTS_UNIT=""
    if [ -n "$prev_date" ]; then
      MIDNIGHT_APP_RESET=1
      rm -f "$STATE_DIR/ad_fallback_streak" "$STATE_DIR/ad_no_slot_streak" 2>/dev/null || true
      log INFO "자정 경과($prev_date → $today) — 틱톡 앱 완전 종료 후 재실행 예약"
      fb_send "MIDNIGHT_ROLLOVER prev=$prev_date today=$today"
    fi
  fi
  if [ -r "$f" ]; then
    local c rv r a s lk pbs pb pbu
    c=$(sed -n 's/^CHECKIN_DONE=//p' "$f" | tail -1)
    rv=$(sed -n 's/^RESERVE_DONE=//p' "$f" | tail -1)
    r=$(sed -n 's/^REWARDS_TODAY=//p' "$f" | tail -1)
    a=$(sed -n 's/^ADS_TODAY=//p' "$f" | tail -1)
    s=$(sed -n 's/^SEARCH_DONE=//p' "$f" | tail -1)
    lk=$(sed -n 's/^LIKE_DONE=//p' "$f" | tail -1)
    case "$c" in 0|1) CHECKIN_DONE="$c" ;; esac
    case "$rv" in 0|1) RESERVE_DONE="$rv" ;; esac
    case "$r" in ''|*[!0-9]*) : ;; *) REWARDS_TODAY="$r" ;; esac
    case "$a" in ''|*[!0-9]*) : ;; *) ADS_TODAY="$a" ;; esac
    case "$s" in ''|*[!0-9]*) : ;; *) SEARCH_DONE="$s" ;; esac
    case "$lk" in 0|1) LIKE_DONE="$lk" ;; esac
    pbs=$(sed -n 's/^POINTS_DAY_START=//p' "$f" | tail -1)
    pb=$(sed -n 's/^POINTS_LAST=//p' "$f" | tail -1)
    pbu=$(sed -n 's/^POINTS_UNIT=//p' "$f" | tail -1)
    case "$pbs" in ''|*[!0-9]*) : ;; *) POINTS_DAY_START="$pbs" ;; esac
    case "$pb" in ''|*[!0-9]*) : ;; *) POINTS_LAST="$pb" ;; esac
    case "$pbu" in P|KRW) POINTS_UNIT="$pbu" ;; esac
  fi
  # 오탐된 ADS_TODAY 리셋 (STATE_DIR/ad_fix_v4 없을 때만 1회)
  if [ ! -f "$STATE_DIR/ad_fix_v4" ]; then
    [ "$ADS_TODAY" -gt 0 ] && { ADS_TODAY=0; save_daily; }
    mkdir -p "$STATE_DIR" 2>/dev/null
    touch "$STATE_DIR/ad_fix_v4" 2>/dev/null || true
  fi
  # 2026-12-20 01:22 AD_BLIND_LIMIT_GUARD 오발동(15/40→40/40) 복구 1회성
  if [ "$today" = "20261220" ] && [ ! -f "$STATE_DIR/fix_1220_ads15" ]; then
    if [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ]; then
      ADS_TODAY=15; save_daily
      rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/bad_card_y" 2>/dev/null || true
      printf '0' >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
    fi
    mkdir -p "$STATE_DIR" 2>/dev/null
    touch "$STATE_DIR/fix_1220_ads15" 2>/dev/null || true
  fi
  # 2026-12-23 00:19 AD_BLIND_LIMIT_GUARD 오발동(0/40→40/40) 복구 1회성
  if [ "$today" = "20261223" ] && [ ! -f "$STATE_DIR/fix_1223_ads0" ]; then
    if [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ]; then
      ADS_TODAY=0; save_daily
      rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/bad_card_y" 2>/dev/null || true
      printf '0' >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
    fi
    mkdir -p "$STATE_DIR" 2>/dev/null
    touch "$STATE_DIR/fix_1223_ads0" 2>/dev/null || true
  fi
  return 0
}

save_daily() {
  local today f
  today=$(date '+%Y%m%d')
  DAILY_DATE="$today"
  f="$STATE_DIR/daily_$today"
  mkdir -p "$STATE_DIR" 2>/dev/null
  {
    printf 'DATE=%s\n' "$today"
    printf 'CHECKIN_DONE=%s\n' "$CHECKIN_DONE"
    printf 'RESERVE_DONE=%s\n' "$RESERVE_DONE"
    printf 'REWARDS_TODAY=%s\n' "$REWARDS_TODAY"
    printf 'ADS_TODAY=%s\n' "$ADS_TODAY"
    printf 'SEARCH_DONE=%s\n' "$SEARCH_DONE"
    printf 'LIKE_DONE=%s\n' "$LIKE_DONE"
    printf 'POINTS_DAY_START=%s\n' "$POINTS_DAY_START"
    printf 'POINTS_LAST=%s\n' "$POINTS_LAST"
    printf 'POINTS_UNIT=%s\n' "$POINTS_UNIT"
    printf 'UPDATED=%s\n' "$(now_s)"
  } >"$f.tmp" 2>/dev/null && mv -f "$f.tmp" "$f" 2>/dev/null
  return 0
}

# ---------------------------------------------------------------- 중복 실행 락
is_our_proc() { # PID
  local pid="$1" cmd=""
  [ -r "/proc/$pid/cmdline" ] || return 1
  cmd=$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)
  case "$cmd" in *tiktok_adb*) return 0 ;; *) return 1 ;; esac
}

acquire_lock() {
  mkdir -p "$STATE_DIR" || return 1
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid"
    return 0
  fi
  local pid
  pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && is_our_proc "$pid"; then
    if [ "$REPLACE_DUP" = "1" ]; then
      log WARN "이미 실행 중인 인스턴스(PID $pid)를 정리하고 시작합니다"
      kill -TERM "$pid" 2>/dev/null
      local i=0
      while [ $i -lt 16 ]; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5; i=$((i + 1))
      done
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
      sleep 0.5
    else
      log ERROR "이미 실행 중입니다 (PID $pid). 중지: bash $SELF stop"
      return 2
    fi
  else
    dbg "오래된 락 정리 (pid=${pid:-none})"
  fi
  rm -rf "$LOCK_DIR" 2>/dev/null
  mkdir "$LOCK_DIR" 2>/dev/null || { log ERROR "락 생성 실패"; return 1; }
  printf '%s\n' "$$" >"$LOCK_DIR/pid"
  return 0
}

release_lock() {
  local pid
  pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  [ "$pid" = "$$" ] && rm -rf "$LOCK_DIR" 2>/dev/null
  return 0
}

# ---------------------------------------------------------------- Firebase 토큰 캐시
#  signInWithPassword 는 프로젝트 계정 쿼터(일일/시간당)를 잡아먹는다.
#  그래서 한 번 받은 idToken(1시간)을 파일에 캐시해 50~55분 그대로 쓰고,
#  만료가 가까워지면 refresh_token 으로 securetoken 에서 갱신한다.
#  (비밀번호 로그인은 캐시도 refresh_token 도 없을 때만 1회)
FB_TOKEN_FILE="${FB_TOKEN_FILE:-$HOME/.tiktok_fb_token.json}"
FB_TOKEN_MARGIN="${FB_TOKEN_MARGIN:-300}"   # 만료 몇 초 전부터 갱신할지(55분 재사용)
FB_C_ID=""; FB_C_REFRESH=""; FB_C_EXP=0

fb_json_get() { # fb_json_get <json> <key>
  printf '%s' "$1" | sed -n "s/.*\"$2\" *: *\"\([^\"]*\)\".*/\1/p" | head -n1
}

fb_cache_read() { # 캐시 파일 → FB_C_ID / FB_C_REFRESH / FB_C_EXP
  FB_C_ID=""; FB_C_REFRESH=""; FB_C_EXP=0
  [ -r "$FB_TOKEN_FILE" ] || return 1
  local raw
  raw=$(cat "$FB_TOKEN_FILE" 2>/dev/null) || return 1
  [ -n "$raw" ] || return 1
  FB_C_ID=$(fb_json_get "$raw" idToken)
  FB_C_REFRESH=$(fb_json_get "$raw" refreshToken)
  FB_C_EXP=$(printf '%s' "$raw" | sed -n 's/.*"expires_at" *: *\([0-9][0-9]*\).*/\1/p' | head -n1)
  case "$FB_C_EXP" in ''|*[!0-9]*) FB_C_EXP=0 ;; esac
  return 0
}

fb_cache_write() { # fb_cache_write <idToken> <refreshToken> <expires_at>
  local dir
  dir=$(dirname "$FB_TOKEN_FILE" 2>/dev/null)
  [ -n "$dir" ] && mkdir -p "$dir" 2>/dev/null
  ( umask 077; printf '{"idToken":"%s","refreshToken":"%s","expires_at":%s}\n' \
      "$1" "$2" "$3" >"$FB_TOKEN_FILE.tmp.$$" 2>/dev/null && \
    mv -f "$FB_TOKEN_FILE.tmp.$$" "$FB_TOKEN_FILE" 2>/dev/null )
  rm -f "$FB_TOKEN_FILE.tmp.$$" 2>/dev/null
  return 0
}

fb_token_use() { # 캐시 토큰을 FB_TOKEN 에 물린다 (만료 마진 전까지 유효)
  local now
  now=$(now_s)
  [ -n "$1" ] && [ "$FB_C_EXP" -gt $(( now + FB_TOKEN_MARGIN )) ] || return 1
  FB_TOKEN="$1"
  FB_TOKEN_TS=$now
  return 0
}

fb_refresh() { # refresh_token → securetoken (signInWithPassword 쿼터 안 씀)
  [ -n "$FB_C_REFRESH" ] || return 1
  local now resp id rtk exp
  now=$(now_s)
  resp=$(curl -s --connect-timeout 3 --max-time 8 -X POST \
    "https://securetoken.googleapis.com/v1/token?key=$FB_KEY" \
    -H 'Content-Type: application/x-www-form-urlencoded' \
    --data-urlencode "grant_type=refresh_token" \
    --data-urlencode "refresh_token=$FB_C_REFRESH" 2>/dev/null) || return 1
  id=$(fb_json_get "$resp" id_token)
  [ -n "$id" ] || return 1
  rtk=$(fb_json_get "$resp" refresh_token)
  [ -n "$rtk" ] || rtk="$FB_C_REFRESH"
  exp=$(fb_json_get "$resp" expires_in)
  case "$exp" in ''|*[!0-9]*) exp=3600 ;; esac
  FB_C_ID="$id"; FB_C_REFRESH="$rtk"; FB_C_EXP=$(( now + exp ))
  fb_cache_write "$id" "$rtk" "$FB_C_EXP"
  fb_token_use "$id" || return 1
  dbg "fb 토큰 refresh_token 갱신 (exp ${exp}s)"
  return 0
}

fb_cache_drop_id() { # idToken 만 버리고 refreshToken 은 남긴다 (401 대응)
  FB_TOKEN=""; FB_TOKEN_TS=0
  [ -n "$FB_C_REFRESH" ] || fb_cache_read
  [ -n "$FB_C_REFRESH" ] && fb_cache_write "" "$FB_C_REFRESH" 0
  FB_C_ID=""; FB_C_EXP=0
  return 0
}

# ---------------------------------------------------------------- Firebase 로그
fb_login() {
  [ "$FB_ON" = "1" ] || return 1
  command -v curl >/dev/null 2>&1 || return 1
  local now resp id rtk exp
  now=$(now_s)

  # 1) 메모리 토큰 재사용
  if [ -n "$FB_TOKEN" ] && [ $(( now - FB_TOKEN_TS )) -lt 3000 ]; then
    return 0
  fi

  # 2) 파일 캐시 재사용 (다른 프로세스/재시작도 그대로)
  fb_cache_read
  fb_token_use "$FB_C_ID" && return 0

  # 3) refresh_token 갱신
  fb_refresh && return 0

  # 4) 캐시·refresh 둘 다 없을 때만 비밀번호 로그인
  resp=$(curl -s --connect-timeout 3 --max-time 8 \
    "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=$FB_KEY" \
    -H 'Content-Type: application/json' \
    -d "{\"email\":\"$FB_EMAIL\",\"password\":\"$FB_PASS\",\"returnSecureToken\":true}" 2>/dev/null)
  id=$(fb_json_get "$resp" idToken)
  if [ -n "$id" ]; then
    rtk=$(fb_json_get "$resp" refreshToken)
    exp=$(fb_json_get "$resp" expiresIn)
    case "$exp" in ''|*[!0-9]*) exp=3600 ;; esac
    FB_C_ID="$id"; FB_C_REFRESH="$rtk"; FB_C_EXP=$(( now + exp ))
    fb_cache_write "$id" "$rtk" "$FB_C_EXP"
    fb_token_use "$id" && return 0
  else
    dbg "fb 로그인 실패: $(printf '%s' "$resp" | head -c 160)"
  fi
  FB_TOKEN=""
  return 1
}

fb_send() { # fb_send "로그문장"
  [ "$FB_ON" = "1" ] || return 0
  local now body code
  now=$(now_s)
  [ "$FB_BACKOFF" -gt "$now" ] && return 0
  if [ -z "$FB_TOKEN" ] || [ $(( now - FB_TOKEN_TS )) -gt 3000 ]; then
    fb_login || { FB_BACKOFF=$(( now + 300 )); dbg "fb login 실패 → 5분 쉼"; return 1; }
  fi
  body="{\"version\":\"$APP_VER\",\"ts\":\"$(now_ms)\",\"log\":\"$(json_escape "$1")\",\"sid\":\"$SID\"}"
  code=$(curl -s --connect-timeout 3 --max-time 6 -o /dev/null -w '%{http_code}' -X POST \
      "$FB_DB/$FB_NODE.json?auth=$FB_TOKEN" \
      -H 'Content-Type: application/json' -d "$body" 2>/dev/null) || code=""
  case "$code" in
    200|201|204) return 0 ;;
    401|403)
      dbg "fb 전송 401/403 → 토큰 갱신 후 1회 재시도"
      fb_cache_drop_id
      fb_login || { FB_BACKOFF=$(( now + 300 )); return 1; }
      code=$(curl -s --connect-timeout 3 --max-time 6 -o /dev/null -w '%{http_code}' -X POST \
          "$FB_DB/$FB_NODE.json?auth=$FB_TOKEN" \
          -H 'Content-Type: application/json' -d "$body" 2>/dev/null) || code=""
      case "$code" in
        200|201|204) return 0 ;;
      esac
      ;;
  esac
  dbg "fb 전송 실패 (code=${code:-none})"
  FB_BACKOFF=$(( now + 120 ))
  return 1
}

fb_send_bg() { fb_send "$@" >/dev/null 2>&1 & return 0; }

# ---------------------------------------------------------------- adb 래퍼
A() { # A <adb 인자...>
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry] adb %s\n' "$*" >&2
    return 0
  fi
  # 1229b: 무선 ADB 가 응답을 잃어도 스크립트가 영영 멈추지 않게 호출당 상한을 건다
  if [ -n "$TIMEOUT_BIN" ] && [ "${ADB_TIMEOUT:-0}" -gt 0 ] 2>/dev/null; then
    "$TIMEOUT_BIN" "$ADB_TIMEOUT" "$ADB_BIN" "$@" 2>/dev/null
  else
    "$ADB_BIN" "$@" 2>/dev/null
  fi
}
ash() { # ash "쉘 안에서 실행할 문자열"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry] adb shell %s\n' "$*" >&2
    return 0
  fi
  if [ -n "$TIMEOUT_BIN" ] && [ "${ADB_TIMEOUT:-0}" -gt 0 ] 2>/dev/null; then
    "$TIMEOUT_BIN" "$ADB_TIMEOUT" "$ADB_BIN" shell "$@" 2>/dev/null
  else
    "$ADB_BIN" shell "$@" 2>/dev/null
  fi
}

adb_serials() { # 'device' 상태인 시리얼 목록
  [ -n "$AWK" ] || return 1
  A devices 2>/dev/null | $AWK 'NR>1 && $2=="device" { print $1 }'
}

# adb_ok — 127.0.0.1 이든 192.168.x.x:port 든 'device' 상태면 성공.
#   기기가 여러 대면 네트워크 기기(host:port)를 골라 ANDROID_SERIAL 로 고정한다.
adb_ok() {
  [ -n "$AWK" ] || return 1
  local out list n pick
  out=$(A devices 2>/dev/null) || return 1
  list=$(printf '%s\n' "$out" | $AWK 'NR>1 && $2=="device" { print $1 }')
  if [ -z "$list" ]; then
    [ "$ANDROID_SERIAL_SET" = "1" ] && { unset ANDROID_SERIAL 2>/dev/null; ANDROID_SERIAL_SET=0; }
    return 1
  fi
  n=$(printf '%s\n' "$list" | grep -c . 2>/dev/null || true)
  case "$n" in ''|*[!0-9]*) n=1 ;; esac
  if [ "$n" -gt 1 ]; then
    pick="$ADB_TARGET"
    if [ -z "$pick" ] || ! printf '%s\n' "$list" | grep -qx "$pick" 2>/dev/null; then
      pick=$(printf '%s\n' "$list" | grep -m1 ':[0-9][0-9]*$' 2>/dev/null || true)
    fi
    [ -z "$pick" ] && pick=$(printf '%s\n' "$list" | head -1)
    [ -n "$pick" ] && { export ANDROID_SERIAL="$pick"; ANDROID_SERIAL_SET=1; }
  elif [ "$ANDROID_SERIAL_SET" = "1" ]; then
    unset ANDROID_SERIAL 2>/dev/null; ANDROID_SERIAL_SET=0
  fi
  return 0
}

load_cfg() { # load_cfg KEY
  [ -r "$CFG_FILE" ] || return 1
  local v
  v=$(sed -n "s/^$1=//p" "$CFG_FILE" 2>/dev/null | tail -1)
  [ -n "$v" ] && printf '%s' "$v"
}
save_cfg() { # save_cfg KEY VALUE
  mkdir -p "$STATE_DIR"
  touch "$CFG_FILE"
  if grep -q "^$1=" "$CFG_FILE" 2>/dev/null; then
    grep -v "^$1=" "$CFG_FILE" >"$CFG_FILE.tmp" 2>/dev/null || true
    printf '%s=%s\n' "$1" "$2" >>"$CFG_FILE.tmp"
    mv "$CFG_FILE.tmp" "$CFG_FILE"
  else
    printf '%s=%s\n' "$1" "$2" >>"$CFG_FILE"
  fi
}

# ---------------------------------------------------------------- 무선 ADB 주소
#  adb pair/connect 는 폰의 '무선 디버깅' 화면에 나오는 Wi-Fi IP 로 붙어야 한다.
#  127.0.0.1 하드코딩은 One UI(삼성) 무선 디버깅에서 실패한다.
normalize_host() {
  printf '%s' "${1:-}" | tr -d ' \r\n' | sed -e 's|^[a-zA-Z]*://||' -e 's|/.*$||'
}

valid_ipv4() { # 사설/공인 IPv4 만 (루프백·링크로컬 제외)
  local ip="${1:-}"
  case "$ip" in ''|*[!0-9.]*) return 1 ;; esac
  printf '%s' "$ip" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
  case "$ip" in 127.*|0.0.0.0|169.254.*) return 1 ;; esac
  return 0
}

sysbin() { # sysbin ip → 실행 경로 (PATH 또는 /system/bin)
  local p
  p=$(command -v "$1" 2>/dev/null || true)
  [ -n "$p" ] && { printf '%s' "$p"; return 0; }
  for p in "/system/bin/$1" "/system/xbin/$1"; do
    [ -x "$p" ] && { printf '%s' "$p"; return 0; }
  done
  return 1
}

iface_ip() { # iface_ip wlan0
  local b; b=$(sysbin ifconfig || true)
  [ -n "$b" ] || return 1
  "$b" "$1" 2>/dev/null \
    | sed -n 's/.*[[:space:]]inet[[:space:]]\{1,\}\(addr:\)\{0,1\}\([0-9][0-9.]*\).*/\2/p' | head -1
}

detect_lan_ip() { # 폰의 Wi-Fi IP 추정 → 없으면 빈 문자열
  local ip="" i ipbin gpbin
  ipbin=$(sysbin ip || true)
  gpbin=$(sysbin getprop || true)

  # 1) Wi-Fi 인터페이스 주소 (가장 확실)
  if [ -n "$ipbin" ]; then
    for i in wlan0 wlan1 eth0; do
      ip=$("$ipbin" -4 addr show dev "$i" 2>/dev/null \
        | sed -n 's/.*[[:space:]]inet[[:space:]]\{1,\}\([0-9][0-9.]*\)\/.*/\1/p' | head -1)
      valid_ipv4 "$ip" && break
      ip=""
    done
  fi
  if [ -z "$ip" ]; then
    for i in wlan0 wlan1 eth0; do
      ip=$(iface_ip "$i")
      valid_ipv4 "$ip" && break
      ip=""
    done
  fi
  # 2) 기본 라우트의 소스 주소
  if [ -z "$ip" ] && [ -n "$ipbin" ]; then
    ip=$("$ipbin" -4 route get 1.1.1.1 2>/dev/null \
      | sed -n 's/.*[[:space:]]src[[:space:]]\{1,\}\([0-9][0-9.]*\).*/\1/p' | head -1)
    valid_ipv4 "$ip" || ip=""
  fi
  # 3) Android DHCP 속성
  if [ -z "$ip" ] && [ -n "$gpbin" ]; then
    for i in dhcp.wlan0.ipaddress dhcp.wlan0.ip dhcp.eth0.ipaddress; do
      ip=$("$gpbin" "$i" 2>/dev/null | tr -d ' \r\n')
      valid_ipv4 "$ip" && break
      ip=""
    done
  fi
  # 4) Termux:API
  if [ -z "$ip" ] && command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    ip=$(termux-wifi-connectioninfo 2>/dev/null \
      | sed -n 's/.*"ip"[[:space:]]*:[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' | head -1)
    valid_ipv4 "$ip" || ip=""
  fi
  printf '%s' "$ip"
}

resolve_adb_host() { # "<결정경로> <host>" 출력 — 환경변수 > config HOST= > 자동 감지 > 127.0.0.1
  local eh ch lan
  eh=$(normalize_host "${ADB_HOST:-}")
  if [ -n "$eh" ]; then printf 'env %s' "$eh"; return 0; fi

  ch=$(normalize_host "$(load_cfg HOST || true)")
  lan=$(detect_lan_ip)

  case "$ch" in
    "")
      if [ -n "$lan" ]; then
        save_cfg HOST "$lan"
        printf 'detect %s' "$lan"
      else
        printf 'loopback 127.0.0.1'
      fi
      return 0
      ;;
    127.0.0.1|localhost)
      printf 'config %s' "$ch"; return 0
      ;;
  esac

  # 예전에 저장한 IP 가 바뀌었으면 현재 Wi-Fi IP 로 갱신
  if [ -n "$lan" ] && [ "$lan" != "$ch" ]; then
    save_cfg HOST "$lan"
    printf 'detect-changed %s' "$lan"; return 0
  fi
  printf 'config %s' "$ch"
}

# adb mdns services 한 줄에서 'host port' 를 뽑는다 (stdin)
#  예: adb-A1B2._adb-tls-connect._tcp.   192.168.0.12:37123
parse_mdns_addr() { # parse_mdns_addr <서비스 이름 조각>
  local svc="$1"
  [ -n "$AWK" ] || return 1
  $AWK -v s="$svc" '
    index($0, s) == 0 { next }
    {
      a = $NF
      if (match(a, /[0-9]+$/) == 0) next
      p = substr(a, RSTART)
      if (p == "" || p + 0 == 0) next
      h = substr(a, 1, RSTART - 2)
      gsub(/^\[|\]$/, "", h)
      if (substr(a, RSTART - 1, 1) != ":") next
      print (h == "" ? "127.0.0.1" : h), p
      exit
    }'
}

mdns_addr() { # mdns_addr <서비스> → "host port"
  A start-server >/dev/null 2>&1
  A mdns services 2>/dev/null | parse_mdns_addr "$1"
}

discover_addr() { mdns_addr "_adb-tls-connect._tcp" | head -1; }
discover_pair_addr() { mdns_addr "_adb-tls-pairing._tcp" | head -1; }

discover_port() {
  local a
  a=$(discover_addr)
  [ -n "$a" ] && { printf '%s' "$a" | cut -d' ' -f2; return 0; }
  return 1
}

adb_note_ok() { # adb_note_ok <host> <port> — 성공한 주소를 기억
  local h="$1" p="$2"
  [ -n "$p" ] && save_cfg PORT "$p"
  if [ -n "$h" ] && [ "$h" != "$ADB_HOST" ]; then
    log INFO "ADB 호스트 갱신: $ADB_HOST → $h"
    ADB_HOST="$h"; ADB_HOST_SRC="connect"
  fi
  [ -n "$h" ] && [ "$h" != "$(load_cfg HOST || true)" ] && save_cfg HOST "$h"
  ADB_TARGET="${h}:${p}"
  adb_ok || true      # ANDROID_SERIAL 고정(여러 대일 때)
  log INFO "ADB 연결됨 ($h:$p)"
  return 0
}

adb_try() { # adb_try <host> <port> → 성공 시 0
  local h="$1" p="$2"
  [ -n "$h" ] && [ -n "$p" ] || return 1
  log INFO "adb connect $h:$p"
  A connect "$h:$p" >/dev/null 2>&1
  sleep 1
  adb_ok
}

adb_connect() { # adb_connect [port]
  local port="${1:-}" addr h p lan
  if adb_ok; then return 0; fi
  A start-server >/dev/null 2>&1
  [ -z "$port" ] && port=$(load_cfg PORT || true)

  # 1) 지금 알고 있는 주소
  if adb_try "$ADB_HOST" "$port"; then adb_note_ok "$ADB_HOST" "$port"; return 0; fi

  # 2) mDNS 로 IP·포트 함께 (무선 디버깅 주소가 바뀐 경우도 잡힌다)
  log INFO "무선 디버깅 주소 자동 탐색..."
  addr=$(discover_addr)
  h=$(printf '%s' "$addr" | cut -d' ' -f1)
  p=$(printf '%s' "$addr" | cut -d' ' -f2)
  if [ -n "$p" ]; then
    [ -z "$h" ] && h="$ADB_HOST"
    if adb_try "$h" "$p"; then adb_note_ok "$h" "$p"; return 0; fi
    [ -z "$port" ] && port="$p"
  fi

  # 3) 현재 Wi-Fi IP + 알고 있는 포트 (IP 만 바뀐 경우)
  lan=$(detect_lan_ip)
  if [ -n "$lan" ] && [ "$lan" != "$ADB_HOST" ] && [ -n "$port" ]; then
    if adb_try "$lan" "$port"; then adb_note_ok "$lan" "$port"; return 0; fi
  fi

  log ERROR "ADB 연결 실패 — 폰의 '무선 디버깅'이 켜져 있는지, IP($ADB_HOST)·포트가 맞는지 확인"
  log INFO "현재 Wi-Fi IP: ${lan:-알 수 없음} · 다시 페어링: bash $SELF setup  (IP 직접 지정: ADB_HOST=192.168.0.12 bash $SELF connect)"
  A devices 2>/dev/null | sed 's/^/    /'
  return 1
}

# 시작 시 한 번 결정 (env > config HOST= > 자동 감지 > 127.0.0.1)
_resolved="$(resolve_adb_host)"
ADB_HOST_SRC="${_resolved%% *}"
ADB_HOST="${_resolved#* }"

# ---------------------------------------------------------------- 기기 상태
fg_pkg() {
  local out=""
  out=$(ash "dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>/dev/null)
  [ -z "$out" ] && out=$(ash "dumpsys activity activities 2>/dev/null | grep -E 'ResumedActivity|mResumedActivity'" 2>/dev/null)
  [ -z "$out" ] && out=$(ash "dumpsys activity top 2>/dev/null | grep -E 'ACTIVITY'" 2>/dev/null)
  [ -z "$out" ] && return 0
  printf '%s\n' "$out" \
    | grep -oE '[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+/[a-zA-Z0-9_.$]+' \
    | head -1 | cut -d/ -f1
}

fg_act() {
  local out=""
  out=$(ash "dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>/dev/null)
  [ -z "$out" ] && out=$(ash "dumpsys activity activities 2>/dev/null | grep -E 'ResumedActivity|mResumedActivity'" 2>/dev/null)
  [ -z "$out" ] && return 0
  printf '%s\n' "$out" \
    | grep -oE '[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+/[a-zA-Z0-9_.$]+' \
    | head -1
}

wake_state() {
  ash "dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+'" 2>/dev/null | cut -d= -f2
}

# ── '진짜 광고' 판정 (2026-12-16 실측) ─────────────────────────────────────────
# 리워드 페이지 `매일 광고 시청하기` 의 [시작] 을 누르면
#   com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.rich.reward.ui.RewardAdActivity
# 가 열리고, 그 화면에만 좌상단 '30 시청하고 3포인트 받기' 배지·우상단 ×(92.5%,7.3%)·하단 파란 CTA 가 있다.
# 반면 같은 페이지의 다른 카드(라이브 영상 시청·잭팟·상자·영상 시청 등)는 LivePlayActivity·이벤트 화면을 열어
# 화면 픽셀만 보면 광고처럼 보인다 → 12-16 새벽 AD_DONE 5/40 이 앱 카드 0/40 인 '가짜 적립'의 원인이었다.
# 그래서 '광고 시작'의 확정 신호는 픽셀이 아니라 이 액티비티로 잡는다.
is_ad_activity() { # $1 = pkg/activity → 0 = 리워드 광고 화면
  case "$1" in
    *RewardAdActivity*|*reward.ui.RewardAd*|*reward.ad.*|*FullScreenAdActivity*) return 0 ;;
  esac
  return 1
}

is_live_activity() { # $1 = pkg/activity → 0 = 틱톡 라이브 화면
  case "$1" in
    *LivePlayActivity*|*/aweme.live.*) return 0 ;;
  esac
  return 1
}

# 라이브 화면에서 '수령하기'/'수령' 버튼이 보이면 먼저 수령한다 (0=수령 탭, 1=미검출)
live_try_claim() {
  ui_refresh >/dev/null 2>&1 || true
  local _lclaim _lcx _lcy
  _lclaim=$(ui_match "수령하기" exact 0 95 | head -1)
  [ -z "$_lclaim" ] && _lclaim=$(ui_match "수령" exact 0 95 | head -1)
  if [ -n "$_lclaim" ]; then
    _lcx=$(printf '%s' "$_lclaim" | cut -f2); _lcy=$(printf '%s' "$_lclaim" | cut -f3)
    if [ -n "$_lcx" ] && [ -n "$_lcy" ]; then
      log INFO "틱톡 라이브 포인트 수령 탭 ($_lcx,$_lcy)"
      tap "$_lcx" "$_lcy"
      fb_send "LIVE_CLAIM xy=$_lcx,$_lcy"
      sleep 1.5
      return 0
    fi
  fi
  return 1
}

# 라이브 화면에서 리워드 페이지로 안전 복귀: back 1회 후 이미 리워드면 추가 back 금지
live_return_to_rewards() {
  local _r _rk
  back; sleep 1.2
  _r=$(analyze_screen || true)
  _rk=$(scan_kind "$_r")
  case "$_rk" in
    REWARD_MAIN|REWARD_SCROLL) return 0 ;;
  esac
  back; sleep 1.5
  return 0
}

# ── '광고 아님'으로 판명된 버튼 자리 기억 (2026-12-16) ───────────────────────────
# 리워드 페이지의 주황 버튼은 광고 카드만이 아니다. 라이브 카드(LivePlayActivity)와
# 캔디병·이벤트 카드(SplashActivity 로 튐)도 똑같이 주황 버튼이다.
# 한 번 '광고 아님'으로 판명된 자리를 기억하지 않으면 매 사이클 같은 자리를 먼저 눌러
# (live_card_y=2150 → 매번 y=2638/2640/2642) 광고 카드까지 가지 못하고 AD_STALE_SCAN 으로 끝났다.
near_y() { # $1=y $2=기준 y $3=허용오차 → 0=가까움
  local a="$1" b="$2" t="${3:-$((H * 30 / 1000))}"
  case "$a" in ''|*[!0-9]*) return 1 ;; esac
  case "$b" in ''|*[!0-9]*) return 1 ;; esac
  [ "$a" -ge $((b - t)) ] && [ "$a" -le $((b + t)) ]
}

y_in_cards() { # $1=y $2="a:b,c:d" — 0=미션 카드 안 버튼(카드 밖은 배너·이벤트 CTA)
  local y="$1" cards="$2"
  case "$y" in ''|*[!0-9]*) return 1 ;; esac
  case "$cards" in ''|none) return 1 ;; esac
  printf '%s' "$cards" | tr ',' '\n' | awk -v y="$y" -F: '{ if (y+0 >= $1+0 && y+0 <= $2+0) f=1 } END { exit f?0:1 }'
}

# $1=y → 0=후순위(라이브·광고 아님으로 확인된 자리). ad_card_y 로 확정된 광고 자리는 제외한다.
bad_card_is() {
  local y="$1" cy ly lyts x ts now tol
  tol=$((H * 30 / 1000))
  cy=$(cat "$STATE_DIR/ad_card_y" 2>/dev/null || true)
  near_y "$y" "$cy" "$tol" && return 1
  # 1229b: live_card_y 는 <y> <ts> 로 저장하고 LIVE_CARD_SEC 동안만 후순위로 민다.
  # (12-28 00:41 의 live y=2500 이 05:42 레이아웃의 2508 을 5시간 뒤에도 막아 NO_SLOT 에 기여했다)
  lyts=$(cat "$STATE_DIR/live_card_y" 2>/dev/null || true)
  now=$(now_s)
  case "$lyts" in
    *' '*)
      ly=${lyts%% *}; lyts=${lyts##* }
      case "$ly" in ''|*[!0-9]*) ly="" ;; esac
      case "$lyts" in ''|*[!0-9]*) lyts=0 ;; esac
      if [ -n "$ly" ] && [ $(( now - lyts )) -lt "${LIVE_CARD_SEC:-3600}" ]; then
        near_y "$y" "$ly" "$tol" && return 0
      fi
      ;;
  esac
  while read -r x ts; do
    case "$x" in ''|*[!0-9]*) continue ;; esac
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    [ $((now - ts)) -ge "${BAD_CARD_SEC:-3600}" ] && continue
    near_y "$y" "$x" "$tol" && return 0
  done <<BADCARD
$(cat "$STATE_DIR/bad_card_y" 2>/dev/null || true)
BADCARD
  return 1
}

# $1=y — '광고 아님'으로 확인된 자리를 기록한다(최근 8곳, BAD_CARD_SEC 동안 유지).
mark_bad_card_y() {
  local y="$1" cy x ts now tol out=""
  case "$y" in ''|*[!0-9]*) return 0 ;; esac
  tol=$((H * 30 / 1000))
  cy=$(cat "$STATE_DIR/ad_card_y" 2>/dev/null || true)
  near_y "$y" "$cy" "$tol" && return 0        # 확정된 광고 자리는 목록에 넣지 않는다
  now=$(now_s)
  while read -r x ts; do
    case "$x" in ''|*[!0-9]*) continue ;; esac
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    [ $((now - ts)) -ge "${BAD_CARD_SEC:-3600}" ] && continue
    near_y "$y" "$x" "$tol" && continue      # 같은 자리는 한 번만
    out="${out}${x} ${ts}
"
  done <<BADCARD
$(cat "$STATE_DIR/bad_card_y" 2>/dev/null || true)
BADCARD
  printf '%s%s %s\n' "$out" "$y" "$now" | tail -n 8 >"$STATE_DIR/bad_card_y" 2>/dev/null || true
  return 0
}

# 배너 대비 상대 오프셋(dy = ban - y) 기반 블랙리스트 — 스크롤 위치가 바뀌어도 같은 검색/드라마 카드 재탭 차단 (2026-12-23 1223b)
# 1229b: dy 만 보면 다른 스크롤 구역(레이아웃)의 정상 후보까지 막혔다(12-28 05:31 레이아웃 [2519,1945,1459,813,169]에서
#   배운 dy 813/1459/169 가 05:42 레이아웃 [1458,813,169,-591]의 모든 후보를 막아 AD_BLIND_NO_SLOT 5연속 → NO_SLOT 폴백).
#   그래서 기록·대조에 스크롤 구역 서명(ad_layout_dys, ad_sig_match 재사용)을 함께 넣는다.
#   파일 한 줄: <구역서명> <dy> <ts>   (구버전 2필드 <dy> <ts> 는 읽을 때 dy 만 대조해 하위 호환 — 1시간 TTL 안에 자연 소멸)
bad_card_dy_is() { # $1=y $2=ban [$3=현재 구역 서명] → 0=차단 대상
  local y="$1" ban="$2" cur="${3:-}" dy ds dx ts now tol
  case "$y$ban" in ''|*[!0-9]*) return 1 ;; esac
  [ "$ban" -gt 0 ] 2>/dev/null || return 1
  dy=$((ban - y))
  [ "$dy" -ge 0 ] || return 1
  tol=$((H * 20 / 1000))
  now=$(now_s)
  while read -r ds dx ts; do
    if [ -z "$ts" ]; then ts="$dx"; dx="$ds"; ds=""; fi   # 구버전 2필드 <dy> <ts>
    case "$dx" in ''|*[!0-9]*) continue ;; esac
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    [ $((now - ts)) -ge "${BAD_CARD_SEC:-3600}" ] && continue
    if [ -n "$ds" ]; then
      # 구역 서명이 있는 기록은 같은 스크롤 구역에서만 차단 (1229b)
      [ -n "$cur" ] || continue
      ad_sig_match "$ds" "$cur" || continue
    fi
    [ "$dy" -ge $((dx - tol)) ] && [ "$dy" -le $((dx + tol)) ] && return 0
  done <<BADCARDDY
$(cat "$STATE_DIR/bad_card_dy" 2>/dev/null || true)
BADCARDDY
  return 1
}

mark_bad_card_dy() { # $1=y $2=ban [$3=scan] — 구역 서명(ad_layout_dys)과 함께 기록 (1229b)
  local y="$1" ban="$2" scan="${3:-}" dys="" dy ds dx ts now tol out=""
  case "$y$ban" in ''|*[!0-9]*) return 0 ;; esac
  [ "$ban" -gt 0 ] 2>/dev/null || return 0
  dy=$((ban - y))
  [ "$dy" -ge 0 ] || return 0
  if [ -n "$scan" ]; then dys=$(ad_layout_dys "$scan" "$ban" 2>/dev/null || true); fi
  tol=$((H * 20 / 1000))
  now=$(now_s)
  while read -r ds dx ts; do
    if [ -z "$ts" ]; then ts="$dx"; dx="$ds"; ds=""; fi
    case "$dx" in ''|*[!0-9]*) continue ;; esac
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    [ $((now - ts)) -ge "${BAD_CARD_SEC:-3600}" ] && continue
    if [ "$dy" -ge $((dx - tol)) ] && [ "$dy" -le $((dx + tol)) ]; then
      if [ -z "$ds" ] || [ -z "$dys" ] || ad_sig_match "$ds" "$dys"; then continue; fi
    fi
    if [ -n "$ds" ]; then out="${out}${ds} ${dx} ${ts}
"; else out="${out}${dx} ${ts}
"; fi
  done <<BADCARDDY
$(cat "$STATE_DIR/bad_card_dy" 2>/dev/null || true)
BADCARDDY
  if [ -n "$dys" ]; then
    printf '%s%s %s %s\n' "$out" "$dys" "$dy" "$now" | tail -n 12 >"$STATE_DIR/bad_card_dy" 2>/dev/null || true
  else
    printf '%s%s %s\n' "$out" "$dy" "$now" | tail -n 12 >"$STATE_DIR/bad_card_dy" 2>/dev/null || true
  fi
  return 0
}

# ── 검색 화면 오탭(AD_BLIND_WRONG_SLOT) 전용 기억 (2026-12-27 1227a, 2026-12-29 1229a) ──
# 검색 미션 카드는 '매일 광고 시청하기' 카드와 높이·배너 상대 오프셋(dy≈683)이 똑같아
# dy 하나로는 구분할 수 없다. 같은 dy 를 검색 오탭에 1시간 막으면 진짜 광고 자리까지
# 막혀 장시간 정체되므로(12-27 실측: 00:52 오탭의 dy 685 가 01:02의 실제 광고 1240을
# 가려 1시간 허비), '같은 스크롤 구역(배너 기준 버튼 상대오프셋 배열)'에서 그 자리가
# 검색 카드였다는 사실만 BAD_WRONG_SLOT_SEC 동안 기억한다.
# 12-28 실측(1229a): 같은 구역이 화면 아래 버튼 하나가 빠진 3버튼 배열로 보이는 경우가 있다
#   ([1453,685,169,-589] ↔ [1452,682,168], [684,168,-590,-966] ↔ [684,170,-590], [1454,684,170,-590] ↔ [685,170,-589]).
#   그래서 서명은 '짧은 쪽이 긴 쪽의 앞부분과 ±24 이내'면 같은 구역으로 본다(뒷부분만 빠짐).
#   진짜 광고 구역([1329,684,170,-590] 등)과 부딪히지 않도록 '접두'만 허용한다 — [684,170,-590] 이
#   [1329,684,170,-590] 의 뒷부분(접미)이라도 같은 구역으로 치면 40/40 광고 자리 자체가 막힌다.
#   한 구역에서 검색 오탭이 확인되면 그 구역의 다른 버튼도 검색·스플래시·라이브였다(12-28: 1226 다음 458,
#   1652 다음 882, 816 다음 2090 Splash) → 오탭한 dy 하나가 아니라 구역 전체(zone)를 막는다.
# 4시간이면 00:44 기록이 04:44 만료돼 04:48([1452,682,168])·06:08([685,170,-589])에 같은 구역을 다시 눌렀다
#   → BAD_WRONG_SLOT_SEC 기본값을 8시간으로 늘렸다.
# 파일 한 줄: <배너 기준 버튼 dy 목록(쉼표)>	<오탭 dy>	<시각>
ad_layout_dys() { # $1=scan $2=ban → 버튼 상대오프셋(내림차순) "a,b,c" (없으면 실패)
  local scan="$1" ban="$2" btns
  case "$ban" in ''|*[!0-9-]*) return 1 ;; esac
  [ "$ban" -gt 0 ] 2>/dev/null || return 1
  btns=$(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p')
  case "$btns" in ''|none) return 1 ;; esac
  printf '%s' "$btns" | tr ',' '\n' | awk -v b="$ban" '
    $1+0>0 { a[++n]=b-$1 }
    END {
      if (n==0) exit 1
      for (i=2;i<=n;i++) { v=a[i]; j=i-1; while (j>0 && a[j]<v) { a[j+1]=a[j]; j-- } a[j+1]=v }
      s=""; for (i=1;i<=n;i++) s=s (i>1?",":"") a[i]
      print s
    }'
}

ad_sig_match() { # $1="a,b,c" $2="a,b,c" → 0=같은 스크롤 구역: 원소 수가 같거나, 짧은 쪽이 긴 쪽의 앞부분과 원소별 ±24 이내(접두 일치, 1229a)
  awk -v a="$1" -v b="$2" 'BEGIN {
    n=split(a, x, ","); m=split(b, y, ",");
    if (n==0 || m==0) exit 1;
    k = (n < m ? n : m);
    for (i=1;i<=k;i++) { d=x[i]-y[i]; if (d<0) d=-d; if (d>24) exit 1 }
    exit 0
  }'
}

mark_wrong_slot_sig() { # $1=scan $2=ban $3=y — 같은 스크롤 구역에서 검색 오탭으로 기억
  local scan="$1" ban="$2" y="$3" dys dy now out="" s_dys s_dy s_ts
  dys=$(ad_layout_dys "$scan" "$ban" 2>/dev/null) || return 0
  [ -n "$dys" ] || return 0
  case "$y" in ''|*[!0-9]*) return 0 ;; esac
  dy=$((ban - y)); [ "$dy" -ge 0 ] || return 0
  now=$(now_s)
  while read -r s_dys s_dy s_ts; do
    case "$s_ts" in ''|*[!0-9]*) continue ;; esac
    [ $(( now - s_ts )) -ge "${BAD_WRONG_SLOT_SEC:-14400}" ] && continue
    if ad_sig_match "$s_dys" "$dys" && [ "$dy" -ge $(( s_dy - 24 )) ] && [ "$dy" -le $(( s_dy + 24 )) ]; then
      continue
    fi
    out="${out}${s_dys} ${s_dy} ${s_ts}
"
  done <<WRONGSIG
$(cat "$STATE_DIR/wrong_slot_sig" 2>/dev/null || true)
WRONGSIG
  printf '%s%s %s %s\n' "$out" "$dys" "$dy" "$now" | tail -n 24 >"$STATE_DIR/wrong_slot_sig" 2>/dev/null || true
  return 0
}

wrong_slot_blocked_dys() { # $1=scan $2=ban → 이 스크롤 구역이 검색 오탭 구역이면 "zone", 아니면 빈값 (1229a: 접두 일치·구역 전체 차단)
  local scan="$1" ban="$2" dys
  dys=$(ad_layout_dys "$scan" "$ban" 2>/dev/null) || return 0
  [ -n "$dys" ] || return 0
  cat "$STATE_DIR/wrong_slot_sig" 2>/dev/null | awk -v cur="$dys" -v now="$(now_s)" -v ttl="${BAD_WRONG_SLOT_SEC:-28800}" '
    function abs(v){ return v<0?-v:v }
    {
      n=split(cur, x, ","); m=split($1, y, ",");
      if (n==0 || m==0) next;
      if (now-$3 >= ttl) next;
      k = (n < m ? n : m);
      ok=1; for(i=1;i<=k;i++){ if (abs(x[i]-y[i])>24) { ok=0; break } }
      if (!ok) next;
      hit=1
    }
    END { if (hit) print "zone" }'
}

wrong_dy_blocked() { # $1=y $2=ban $3="zone 또는 dy 목록" → 0=이 스크롤 구역이 검색 오탭 구역이거나 그 자리가 오탭 자리
  local y="$1" ban="$2" list="$3" d dy
  case " $list " in *" zone "*) return 0 ;; esac
  case "$y" in ''|*[!0-9]*) return 1 ;; esac
  case "$ban" in ''|*[!0-9-]*) return 1 ;; esac
  [ "$ban" -gt 0 ] 2>/dev/null || return 1
  [ -n "$list" ] || return 1
  dy=$((ban - y))
  for d in $list; do
    [ "$dy" -ge $((d - 24)) ] && [ "$dy" -le $((d + 24)) ] && return 0
  done
  return 1
}

# 광고 탐색 실패 쿨다운 백오프 (2026-12-27 1227a): 600 → 1200 → 1800(상한)초.
# 12-27 실측: 1800초 쿨다운이면 다음 리워드 사이클(1200초 뒤)이 아직 쿨다운 중이라
# 한 사이클을 통째로 건너뛰고 그 다음(+2400초)에야 재시도해 실질 정지가 40분이었다.
# 첫 단계 600초면 다음 사이클(1200초 뒤)이 쿨다운 밖이라 20분 만에 재시도한다.
# 연속 실패가 이어질수록 1200 → 1800초로 늘리고, 광고 완료(AD_DONE) 때 되돌린다.
ad_fallback_cooldown() { # 표준출력=쿨다운 초. $STATE_DIR/ad_fallback_streak 를 하나 올린다
  local n cd max
  n=$(cat "$STATE_DIR/ad_fallback_streak" 2>/dev/null || echo 0)
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n + 1))
  printf '%s' "$n" >"$STATE_DIR/ad_fallback_streak" 2>/dev/null || true
  max="${AD_FALLBACK_MAX_SEC:-1800}"
  case "$n" in
    1) cd="${AD_FALLBACK_BASE_SEC:-600}" ;;
    2) cd=$(( ${AD_FALLBACK_BASE_SEC:-600} * 2 )) ;;
    *) cd="$max" ;;
  esac
  [ "$cd" -gt "$max" ] && cd="$max"
  printf '%s' "$cd"
}

save_ad_card_pos() { # $1=y $2=ban — 확정 광고 자리(y)와 배너 상대오프셋(ad_card_dy)을 함께 저장 (1227a)
  local y="$1" ban="$2"
  printf '%s' "$y" >"$STATE_DIR/ad_card_y" 2>/dev/null || true
  if [ "${ban:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s' "$((ban - y))" >"$STATE_DIR/ad_card_dy" 2>/dev/null || true
  else
    rm -f "$STATE_DIR/ad_card_dy" 2>/dev/null || true
  fi
  return 0
}

ad_no_slot_stage() { # $1=AD_BLIND_NO_SLOT 연속 횟수 → retry | reseek | cooldown (1227a)
  local n="$1" max="${AD_NO_SLOT_RESEEK_MAX:-5}"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  if [ "$n" -ge "$max" ]; then printf 'cooldown'
  elif [ "$n" -ge 3 ]; then printf 'reseek'
  else printf 'retry'; fi
}

# 경량 효율 요약 한 줄 — 1229b (HEARTBEAT 형식은 그대로 두고 STATS 를 따로 남긴다)
ad_stats_line() {
  local rate="-" cycavg="-" up
  [ "${AD_TRIES:-0}" -gt 0 ] 2>/dev/null && rate=$(( ${AD_OKS:-0} * 100 / AD_TRIES ))%
  [ "${CYCLE_FLOW_N:-0}" -gt 0 ] 2>/dev/null && cycavg=$(( ${CYCLE_FLOW_SUM:-0} / CYCLE_FLOW_N ))s
  up=$(( $(now_s) - ${START_TS:-$(now_s)} ))
  printf 'STATS up=%ss cyc=%s reward=%s ad_start=%s ad_done=%s rate=%s wrong_slot=%s not_ad=%s no_start=%s no_slot=%s fallback=%s ret_fail=%s last_cycle=%ss avg_cycle=%s' \
    "$up" "${CYCLES:-0}" "${REWARDS:-0}" "${AD_TRIES:-0}" "${AD_OKS:-0}" "$rate" \
    "${WRONG_SLOT_CNT:-0}" "${NOT_AD_CNT:-0}" "${NO_START_CNT:-0}" "${NO_SLOT_CNT:-0}" \
    "${FALLBACK_CNT:-0}" "${RETURN_FAIL_CNT:-0}" "${LAST_CYCLE_SEC:-0}" "$cycavg"
}

# 광고가 아닌 화면(라이브·이벤트·스플래시·팝업)에서 리워드로 확실히 돌아온다.
# 0=리워드 확인, 1=실패(이번 사이클 중단), 2=사용자가 다른 앱 사용 중.
# 한 번 back 으로 못 돌아오면 남은 이벤트 화면·로딩이므로 조금 기다렸다 다시 보고,
# 그래도 아니면 포인트 탭으로 되돌린다(두 번 back 하면 리워드 페이지를 나간다).
return_to_rewards() { # [최대 시도]
  local tries="${1:-2}" i=0 s k _rakt _sw
  while [ "$i" -lt "$tries" ]; do
    i=$((i + 1))
    user_using_other_app && return 2
    [ "$(fg_pkg)" = "$PKG" ] || { ensure_tiktok >/dev/null 2>&1 || true; sleep 2; }
    # 1229b: SplashActivity/MainActivity 에서 back 은 앱을 밖으로 내보낸다(12-20~21 실측, AD_RETURN_FAIL 19/19 가 SplashActivity).
    #   - 스플래시: back 대신 끝나길 기다리고, 6초가 지나도 남아 있으면 MainActivity 를 다시 앞으로 당긴다
    #   - MainActivity(피드 탭): back 없이 아래 공통 경로의 포인트 탭 복귀를 쓰게 둔다
    _rakt=$(fg_act)
    case "$_rakt" in
      *SplashActivity*|*splash*)
        _sw=0
        while [ "$_sw" -lt 6 ]; do
          sleep 1; _sw=$((_sw + 1))
          _rakt=$(fg_act)
          case "$_rakt" in *SplashActivity*|*splash*) : ;; *) break ;; esac
        done
        case "$_rakt" in
          *SplashActivity*|*splash*)
            log INFO "스플래시 화면 지속 — back 대신 틱톡 메인 재진입"
            launch_tiktok >/dev/null 2>&1 || true
            sleep 2.5
            ;;
        esac
        s=$(analyze_screen || true); k=$(scan_kind "$s")
        ;;
      *MainActivity*) s=$(analyze_screen || true); k=$(scan_kind "$s") ;;
      *)
        back; sleep 1.4
        s=$(analyze_screen || true); k=$(scan_kind "$s")
        ;;
    esac
    if [ "$(scan_kcp "$s")" = "1" ]; then
      dismiss_kcp_modal || true
      recover_from_withdraw || true
      s=$(analyze_screen || true); k=$(scan_kind "$s")
    fi
    case "$k" in
      REWARD_MAIN|REWARD_SCROLL) return 0 ;;
      POPUP_MODAL) close_popups >/dev/null 2>&1 || true ;;
    esac
    # 이벤트·웹뷰·스플래시 로딩은 몇 초 걸린다 — 한 번 더 기다렸다 본다
    sleep 2.2
    s=$(analyze_screen || true); k=$(scan_kind "$s")
    if [ "$(scan_kcp "$s")" = "1" ]; then
      dismiss_kcp_modal || true
      recover_from_withdraw || true
      s=$(analyze_screen || true); k=$(scan_kind "$s")
    fi
    case "$k" in
      REWARD_MAIN|REWARD_SCROLL) return 0 ;;
    esac
    # 12-16 실측: 이벤트(캔디병) 화면은 스캔이 리워드 페이지처럼 보여(카드·슬롯이 뒤에 비침)
    # back 한 번으로 안 닫힌다. 포인트 탭을 먼저 누르면 모달 안 버튼을 눌러 더 깊이 들어가므로
    # back 을 한 번 더 먼저 누른 뒤에만 탭으로 돌아간다.
    # 단, 리워드 페이지에서 back 을 두 번 누르면 앱 밖(런처)까지 나가므로(12-16 11:08 실측),
    # 빈 화면·모달처럼 카드도 슬롯도 없는 경우에만 back 을 하나 더 누른다.
    case "$k" in
      AD_OR_SUB|''|ERR*)
        case "$(fg_act)" in
          *MainActivity*|*SplashActivity*) : ;;
          *)
            back; sleep 1.6
            s=$(analyze_screen || true); k=$(scan_kind "$s")
            if [ "$(scan_kcp "$s")" = "1" ]; then
              dismiss_kcp_modal || true
              recover_from_withdraw || true
              s=$(analyze_screen || true); k=$(scan_kind "$s")
            fi
            case "$k" in
              REWARD_MAIN|REWARD_SCROLL) return 0 ;;
            esac
            ;;
        esac
        ;;
    esac
    [ "$(fg_pkg)" = "$PKG" ] || { ensure_tiktok >/dev/null 2>&1 || true; sleep 1.5; }
    tap_rewards_tab >/dev/null 2>&1 || true
    sleep 3
    s=$(analyze_screen || true); k=$(scan_kind "$s")
    case "$k" in
      REWARD_MAIN|REWARD_SCROLL) return 0 ;;
    esac
    log WARN "리워드 복귀 시도 $i/$tries 실패 (KIND=${k:-?})"
  done
  return 1
}

# 광고 탭 뒤 RewardAdActivity 가 뜨기를 기다린다. 0=뜸(표준출력=activity), 1=안 뜸(표준출력=마지막 activity)
ad_wait_start() { # [최대초]
  local max="${1:-7}" i=0 a=""
  while [ "$i" -lt "$max" ]; do
    a=$(fg_act)
    if is_ad_activity "$a"; then printf '%s' "$a"; return 0; fi
    i=$((i + 1))
    sleep 1
  done
  printf '%s' "$a"
  return 1
}

# 포커스 창(mCurrentFocus) — 시스템 알림창·퀵세팅이 앱 위에 떠 있는지 본다.
focus_win() {
  ash "dumpsys window 2>/dev/null | grep -m1 'mCurrentFocus'" 2>/dev/null | tr -d '\r'
}

# 알림창(NotificationShade)·퀵세팅 패널이 포커스를 잡고 있으면 0.
# 2026-12-16 실측: 알림창이 내려온 채 4시간 28분 동안 mFocusedApp 은 틱톡이라 fg_pkg() 가 "틱톡이 앞"으로
# 통과했고, 화면 픽셀은 알림창 토글만 보여 SLOTS=837:G,1147:G(KIND=REWARD_SCROLL)로 오인 → AD_NO_CARD 164연속.
# 탭·스와이프도 전부 알림창으로 들어가 밝기·볼륨만 움직였고 AD_DONE 0건/checkin=0 이었다.
is_shade_open() {
  local out
  out=$(focus_win)
  case "$out" in
    *NotificationShade*|*QuickSettings*|*StatusBar*) return 0 ;;
  esac
  return 1
}

# 알림창 닫기: CLOSE_SYSTEM_DIALOGS 브로드캐스트 → cmd statusbar collapse → 위로 스와이프 순.
# 12-16 실측: 이 기기(SM-S937N)에서는 collapse·BACK 이 먹히지 않고 브로드캐스트만 즉시 닫았다.
close_shade() { # 0=닫힘(이미 닫힘 포함), 1=여전히 열려 있음
  is_shade_open || return 0
  ash "am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS" >/dev/null 2>&1
  sleep 0.8
  is_shade_open || { log INFO "알림창 닫음(브로드캐스트)"; fb_send "SHADE_CLOSED by=broadcast"; return 0; }
  ash "cmd statusbar collapse" >/dev/null 2>&1
  sleep 0.8
  is_shade_open || { log INFO "알림창 닫음(statusbar)"; fb_send "SHADE_CLOSED by=statusbar"; return 0; }
  if [ "${W:-0}" -gt 0 ] && [ "${H:-0}" -gt 0 ]; then
    ash "input swipe $((W * 50 / 100)) $((H * 88 / 100)) $((W * 50 / 100)) $((H * 45 / 100)) 250" >/dev/null 2>&1
    sleep 0.8
    is_shade_open || { log INFO "알림창 닫음(스와이프)"; fb_send "SHADE_CLOSED by=swipe"; return 0; }
  fi
  return 1
}

# 잠금 여부: 키가드 플래그 · 포커스가 키가드 · 시스템UI 키가드
is_locked() {
  local out
  # 12-16 07:01 실측: 이 기기(SM-S937N)는 mFocusedApp 이 틱톡이라 fg_pkg() 가 "틱톡이 앞"으로 통과했고,
  # 키가드 플래그도 안 잡혀 잠금 대기 없이 6분마다 NOT_ON_REWARDS → 틱톡 재시작만 반복했다.
  # 잠금해제 암호 입력창(Bouncer)이 포커스를 잡고 있으면 잠긴 상태로 본다.
  out=$(focus_win)
  case "$out" in *Bouncer*|*Keyguard*) return 0 ;; esac
  out=$(ash "dumpsys window 2>/dev/null | grep -E 'mShowingLockscreen|mDreamingLockscreen|KeyguardShowing|keyguardShowing|mKeyguardShowing|isStatusBarKeyguard'" 2>/dev/null)
  case "$out" in *"=true"*|*"isStatusBarKeyguard=true"*) return 0 ;; esac
  out=$(ash "dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>/dev/null)
  case "$out" in *eyguard*|*Bouncer*) return 0 ;; esac
  return 1
}

wm_size() {
  local o ov
  o=$(ash "wm size" 2>/dev/null)
  ov=$(printf '%s' "$o" | sed -n 's/.*Override size: *\([0-9][0-9]*\)x\([0-9][0-9]*\).*/\1 \2/p' | head -1)
  if [ -z "$ov" ]; then
    ov=$(printf '%s' "$o" | sed -n 's/.*Physical size: *\([0-9][0-9]*\)x\([0-9][0-9]*\).*/\1 \2/p' | head -1)
  fi
  W=$(printf '%s' "$ov" | cut -d' ' -f1)
  H=$(printf '%s' "$ov" | cut -d' ' -f2)
  case "$W" in ''|*[!0-9]*) W=0 ;; esac
  case "$H" in ''|*[!0-9]*) H=0 ;; esac
  [ "$W" -gt 0 ] && [ "$H" -gt 0 ]
}

resolve_activity() {
  local r
  r=$(ash "cmd package resolve-activity --brief $PKG" 2>/dev/null | tail -1)
  case "$r" in
    "$PKG"/*) printf '%s' "$r"; return 0 ;;
  esac
  return 1
}

user_using_other_app() {
  local fg
  fg=$(fg_pkg)
  [ -n "$fg" ] && [ "$fg" != "unknown" ] && [ "$fg" != "$PKG" ] && [ "$fg" != "com.android.systemui" ] \
    && ! is_launcher_pkg "$fg" && ! is_ad_pkg "$fg"
}

launch_tiktok() {
  if [ "${ALLOW_LAUNCH:-0}" != "1" ] && user_using_other_app; then
    log INFO "사용자 앱 사용 중 — 틱톡 실행 보류"
    return 2
  fi
  local act
  act="${TIKTOK_ACT:-}"
  if [ -z "$act" ]; then
    act=$(resolve_activity || true)
    [ -n "$act" ] && { TIKTOK_ACT="$act"; save_cfg ACT "$act"; }
  fi
  dbg "launch act=${act:-monkey}"
  if [ -n "$act" ]; then
    if A shell am start -W -n "$act" >/dev/null 2>&1; then
      return 0
    fi
    dbg "am start 실패 → monkey 폴백"
    TIKTOK_ACT=""; save_cfg ACT ""
  fi
  A shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  return 0
}

# ---------------------------------------------------------------- 입력 동작
raw_key() { A shell input keyevent "$1" >/dev/null 2>&1; }
tap()  { [ "$(fg_pkg)" = "$PKG" ] || return 2; A shell input tap "$1" "$2" >/dev/null 2>&1; }
key()  { [ "$(fg_pkg)" = "$PKG" ] || return 2; A shell input keyevent "$1" >/dev/null 2>&1; }
swipe() { [ "$(fg_pkg)" = "$PKG" ] || return 2; A shell input swipe "$1" "$2" "$3" "$4" "$5" >/dev/null 2>&1; }
back() { key KEYCODE_BACK; }

nap() { # nap 초 — 중지 파일을 보며 1초씩
  local n="${1:-1}" i=0
  while [ "$i" -lt "$n" ]; do
    [ -f "$STOP_FILE" ] && return 1
    sleep 1
    i=$((i + 1))
  done
  return 0
}

# ---------------------------------------------------------------- 화면 XML
UI_TABLE=""; UI_OK=0; UI_RAW=""; LAST_DUMP_DIAG=""

dump_ui() {
  local mode="${1:-compressed}" f=/data/local/tmp/tiktok_ui.xml xml="" i=0 out="" flag="--compressed"
  [ "$mode" = "raw" ] && flag=""
  ash "rm -f $f" >/dev/null 2>&1          # 옛 파일을 읽지 않도록 먼저 지운다
  while [ "$i" -lt 2 ]; do
    if command -v timeout >/dev/null 2>&1; then
      out=$(timeout 12 adb ${ADB_DEV:+-s "$ADB_DEV"} shell "uiautomator dump $flag $f 2>&1" 2>&1 || true)
    else
      out=$(ash "uiautomator dump $flag $f 2>&1" 2>&1)
    fi
    xml=$(ash "cat $f 2>/dev/null" 2>/dev/null)
    case "$xml" in
      *"<hierarchy"*) LAST_DUMP_DIAG=""; printf '%s' "$xml"; return 0 ;;
    esac
    sleep 1
    i=$((i + 1))
  done
  LAST_DUMP_DIAG="err=$(printf '%s' "$out" | tr '\n\r\t' '   ' | cut -c1-100) xml_len=${#xml}"
  return 1
}

_parse_ui_table() {
  local xml="$1"
  UI_TABLE=$(printf '%s' "$xml" | sed 's/<node /\n<node /g' | $AWK '
    {
      if ($0 !~ /^<node /) next
      t=""; d=""; b=""; c="-"
      if (match($0, / text="[^"]*"/))        t = substr($0, RSTART+7,  RLENGTH-8)
      if (match($0, / content-desc="[^"]*"/)) d = substr($0, RSTART+15, RLENGTH-16)
      if (match($0, /bounds="\[[0-9-]+,[0-9-]+\]\[[0-9-]+,[0-9-]+\]"/)) b = substr($0, RSTART+8, RLENGTH-9)
      if ($0 ~ /clickable="true"/) c = "C"
      if (t == "" && d == "") next
      gsub(/\t/, " ", t); gsub(/\t/, " ", d)
      printf "%s\t%s\t%s\t%s\n", c, t, d, b
    }')
  case "$UI_TABLE" in
    *"&amp;"*) UI_TABLE=$(printf '%s\n' "$UI_TABLE" | sed 's/&amp;/\&/g; s/&quot;/"/g; s/&lt;/</g; s/&gt;/>/g') ;;
  esac
}

ui_refresh() {
  local xml pkgs
  if ! xml=$(dump_ui compressed); then
    UI_OK=0; UI_TABLE=""; UI_RAW=""; UI_LAST_FAIL_TS=$(now_s)
    dbg "uiautomator dump 실패 (영상 재생 중일 수 있음)"
    return 1
  fi
  UI_RAW="$xml"
  [ -n "$AWK" ] || { UI_OK=0; UI_TABLE=""; UI_LAST_FAIL_TS=$(now_s); return 1; }
  _parse_ui_table "$xml"
  if [ -z "$UI_TABLE" ]; then
    # --compressed 가 WebView/커스텀 뷰를 생략해 빈 껍데기만 줄 때 비압축 1회 폴백
    if xml=$(dump_ui raw); then
      UI_RAW="$xml"
      _parse_ui_table "$xml"
    fi
  fi
  if [ -n "$UI_TABLE" ]; then
    UI_OK=1
    UI_LAST_OK_TS=$(now_s)
    return 0
  fi
  UI_OK=0
  UI_LAST_FAIL_TS=$(now_s)
  local nt nd cls rids
  nt=$(printf '%s' "$UI_RAW" | grep -oE 'text="[^"]+"' | head -n 5 | tr '\n' '|' | cut -c1-80)
  nd=$(printf '%s' "$UI_RAW" | grep -oE 'content-desc="[^"]+"' | head -n 5 | tr '\n' '|' | cut -c1-80)
  cls=$(printf '%s' "$UI_RAW" | grep -oE 'class="[^"]+"' | sort -u | sed 's/class="//; s/"$//; s/.*\.//' | tr '\n' ',' | cut -c1-90)
  rids=$(printf '%s' "$UI_RAW" | grep -oE 'resource-id="[^"]+"' | sort -u | sed 's/resource-id="//; s/"$//; s/.*:id\///' | tr '\n' ',' | cut -c1-100)
  LAST_DUMP_DIAG="empty_table raw_len=${#UI_RAW} nt=${nt:-none} nd=${nd:-none} cls=${cls:-none} ids=${rids:-none}"
  return 1
}

# 1229b: 리워드 화면은 uiautomator idle 오류로 덤프가 12초 타임아웃을 두 번 돌고 실패하는 경우가 많다
# (실측: AD_CARD_FOUND→다음 이벤트 17초 vs 55~62초 두 갈래, 차이 ≈38초/사이클).
# 방금 실패했으면(UI_OK≠1) 같은 화면에서 곧바로 다시 덤프하지 않고 블라인드 픽셀 경로로 넘어간다.
ui_refresh_opt() {
  [ "${UI_OK:-0}" = "1" ] && { ui_refresh; return $?; }
  if [ $(( $(now_s) - ${UI_LAST_FAIL_TS:-0} )) -lt "${UI_RETRY_GAP:-25}" ]; then
    UI_OK=0; UI_TABLE=""; UI_RAW=""
    return 1
  fi
  ui_refresh
}

# ui_match <찾을글자> [exact|sub] [minY%] [maxY%]
#   출력: 클릭가능여부 \t centerX \t centerY \t x1 \t y1 \t x2 \t y2 \t text \t desc
ui_match() {
  local q="$1" mode="${2:-sub}" ymin="${3:-0}" ymax="${4:-100}"
  [ -n "$UI_TABLE" ] && [ -n "$AWK" ] || return 1
  printf '%s\n' "$UI_TABLE" | $AWK -F'\t' \
    -v q="$q" -v mode="$mode" -v H="${H:-1000}" -v ymin="$ymin" -v ymax="$ymax" '
    {
      c=$1; t=$2; d=$3; b=$4
      if (b == "") next
      ok = 0
      if (mode == "exact") { if (t == q || d == q) ok = 1 }
      else { if (index(t, q) > 0 || index(d, q) > 0) ok = 1 }
      if (!ok) next
      gsub(/[][]/, " ", b); gsub(/,/, " ", b); gsub(/ +/, " ", b); split(b, p, " ")
      if (p[4] == "") next
      x1=p[1]+0; y1=p[2]+0; x2=p[3]+0; y2=p[4]+0
      cx=int((x1+x2)/2); cy=int((y1+y2)/2)
      r=(cy*100)/H
      if (r < ymin || r > ymax) next
      printf "%s\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s\n", c, cx, cy, x1, y1, x2, y2, t, d
    }'
}

ui_has() { ui_match "$1" "${2:-sub}" "${3:-0}" "${4:-100}" | head -1 | grep -q . ; }

ui_has_any() {
  local k
  for k in "$@"; do ui_has "$k" sub && return 0; done
  return 1
}

ui_sig() {
  [ -n "$UI_TABLE" ] || { printf 'none'; return 0; }
  printf '%s\n' "$UI_TABLE" | $AWK -F'\t' '$2 != "" { printf "%s/", $2; next } $3 != "" { printf "[%s]/", $3 }' | cut -c1-160
}

ui_texts() {
  [ -n "$UI_TABLE" ] || { printf 'none'; return 0; }
  printf '%s\n' "$UI_TABLE" | $AWK -F'\t' '$2 != "" { printf "%s/", $2; next } $3 != "" { printf "[%s]/", $3 }' | cut -c1-220
}

tap_line() { # ui_match 출력 한 줄을 탭
  local line="$1" cx cy
  cx=$(printf '%s' "$line" | cut -f2)
  cy=$(printf '%s' "$line" | cut -f3)
  case "$cx$cy" in ''|*[!0-9]*) return 1 ;; esac
  tap "$cx" "$cy"
  dbg "tap $cx,$cy"
  return 0
}

tap_text() { # tap_text 글자 [exact|sub] [minY%] [maxY%]
  local line
  line=$(ui_match "$1" "${2:-sub}" "${3:-0}" "${4:-100}" | head -1)
  [ -n "$line" ] || return 1
  tap_line "$line"
}

# ---------------------------------------------------------------- 화면 판정
on_rewards() {
  local k
  for k in "${REWARD_KEYS[@]}"; do
    ui_has "$k" sub && return 0
  done
  return 1
}

wrong_screen_kind() { # 틀린 화면이면 이름 출력, 아니면 빈 값
  if ui_has "캠페인 이용 약관" sub || ui_has "이용 약관" sub; then echo terms; return; fi
  if ui_has "튜토리얼" sub || ui_has "돌리고 받으세요" sub || { ui_has "기회 더 받기" sub && ui_has "남은 횟수" sub; } || { ui_has "돌리기" sub && ui_has_any "남은 횟수" "기회" "룰렛" "포인트" "리워드"; }; then echo roulette; return; fi
  if ui_has "히트" sub && ui_has "챌린지" sub; then echo hit; return; fi
  if ui_has "최근 검색어" sub || ui_has "인기 검색어" sub; then echo search; return; fi
  if ui_has "본인 인증" sub || ui_has "출금하려면" sub || ui_has "교환 센터" sub || ui_has "출금 방법" sub || ui_has "출금 계좌" sub; then echo withdraw; return; fi
  if ui_has "이벤트 설명" sub || ui_has "랭킹 대전" sub || ui_has "친구 초대하고 티켓" sub; then echo eventdesc; return; fi
  if ui_has "We use cookies" sub || ui_has "Accept all" sub; then echo browser; return; fi
  echo ""
}

close_popups() {
  local pass=0 acted line _ks
  # 글자 덤프가 죽어 있는 동안(UI_OK=0)에는 아래 덤프 기반 루프가 8초 타임아웃을 수십 번 돌아
  # 한 사이클이 5~10분씩 멈춘다(12-16 06:52 캔디 이벤트 화면에서 실제로 멈춤).
  # 이때는 back 두 번으로만 빠르게 빠져나온다(팝업·이벤트는 back 으로 닫힌다).
  if [ "${UI_OK:-0}" != "1" ]; then
    local _s _k _i
    _i=0
    while [ "$_i" -lt 2 ]; do
      _s=$(analyze_screen || true)
      # KCP 본인인증 팝업은 back 으로 안 닫힌다 — '나중에'로 닫고 교환 센터면 리워드로 복귀
      if [ "$(scan_kcp "$_s")" = "1" ]; then
        dismiss_kcp_modal || true
        recover_from_withdraw || true
        _s=$(analyze_screen || true)
      fi
      _k=$(printf '%s\n' "$_s" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      case "$_k" in REWARD_MAIN) return 0 ;; esac
      _i=$((_i + 1))
      # 0101a: 피드·리워드 탭(MainActivity)이나 광고 화면에서 back 을 누르면 앱이 홈으로 나가거나
      #   광고가 닫히지 않는다 — 이 경우 back 대신 그대로 두고 호출자에게 맡긴다.
      #   (01-01 실측: 피드에서 back 두 번 → 홈 → PT_TAB_RELAUNCH try=1 반복)
      case "$(blind_scan_action "$_s" "$(fg_act 2>/dev/null || true)" 0)" in
        feed|none|adclose) return 0 ;;
      esac
      [ "$(scan_kcp "$_s")" = "1" ] || { back; sleep 1.2; }
    done
    return 0
  fi
  while [ "$pass" -lt 2 ]; do
    acted=0
    ui_refresh || return 0
    # 1) 확실한 닫기/나중에/건너뛰기 글자
    local k
    for k in "나중에 하기" "취소" "나중에" "허용 안 함" "건너뛰기" "Skip" "닫기" "Close" "✕" "✖" "×" "X"; do
      if line=$(ui_match "$k" exact 0 100 | head -1) && [ -n "$line" ]; then
        tap_line "$line" && { dbg "pop=$k"; sleep 1; acted=1; }
        ui_refresh || break
      fi
    done
    # 1b) 상단(0~22%) 부분일치 닫기/건너뛰기 + resource-id 기반 X 아이콘
    for k in "닫기" "Close" "close" "Skip" "skip" "건너뛰기"; do
      if line=$(ui_match "$k" sub 0 22 | head -1) && [ -n "$line" ]; then
        tap_line "$line" && { dbg "pop_top=$k"; sleep 1; acted=1; }
        ui_refresh || break
      fi
    done
    if [ -n "${UI_RAW:-}" ] && [ -n "${AWK:-}" ]; then
      local rid_xy
      rid_xy=$(printf '%s' "$UI_RAW" | sed 's/<node /\n<node /g' | $AWK -v H="${H:-1000}" '
        {
          if ($0 !~ /^<node /) next
          rid=""
          if (match($0, /resource-id="[^"]*"/)) {
            rid = substr($0, RSTART+13, RLENGTH-14)
          }
          if (tolower(rid) !~ /(close|dismiss|skip|cancel)/) next
          if (!match($0, /bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"/)) next
          b = substr($0, RSTART+8, RLENGTH-9)
          gsub(/[][]/, " ", b); gsub(/,/, " ", b); gsub(/ +/, " ", b); split(b, p, " ")
          x1=p[1]+0; y1=p[2]+0; x2=p[3]+0; y2=p[4]+0
          if (y2 <= int(H * 25 / 100) && (x2 - x1) <= 260) {
            printf "%d %d\n", int((x1+x2)/2), int((y1+y2)/2)
            exit
          }
        }')
      if [ -n "$rid_xy" ]; then
        tap ${rid_xy% *} ${rid_xy#* } && { dbg "pop=rid_close"; sleep 1; acted=1; ui_refresh || true; }
      fi
    fi
    # 1c) Google Play 인앱 스토어 오버레이(우상단 X 버튼이 덤프에서 빠지는 경우)
    if ui_has "Play 스토어 앱에서 보기" sub || ui_has "Google Play 로고" sub; then
      dbg "pop=play_overlay_x"
      tap $((W * 92 / 100)) $((H * 74 / 1000))
      sleep 1.5
      ui_refresh || true
      if ui_has "Play 스토어 앱에서 보기" sub || ui_has "Google Play 로고" sub; then
        back; sleep 1
        ui_refresh || true
      fi
      acted=1
    fi
    # 2) 리워드 팝업
    if ui_has "축하합니다" sub && ui_has "받은 리워드" sub; then
      tap_text "확인" exact && { dbg "pop=reward_ok"; sleep 1; acted=1; ui_refresh; }
    fi
    if ui_has "연속 출석체크에 실패" sub || ui_has "출석체크 미션" sub; then
      tap_text "확인하기" exact && { dbg "pop=checkin"; sleep 1; acted=1; ui_refresh; }
    fi
    if ui_has "연속 출석하고" sub && ui_has "출석하기" exact; then
      tap_text "출석하기" exact && {
        dbg "pop=daily_checkin"
        CHECKIN_DONE=1; save_daily
        fb_send "CHECKIN_OK src=popup"
        sleep 1; acted=1; ui_refresh
      }
    fi
    # 3) '추가 리워드' / '광고 시청하고 획득하기' 유도 팝업 → 광고 보지 않고 닫기
    if ui_has "추가 리워드" sub || ui_has "나중에 하기" sub || ui_has "나중에" exact || ui_has "광고 시청" sub || ui_has "획득하기" sub; then
      if tap_text "나중에 하기" sub || tap_text "나중에" exact || tap_text "건너뛰기" sub || tap_text "닫기" sub; then
        sleep 1; acted=1
      else
        tap $((W * 50 / 100)) $((H * 676 / 1000))
        sleep 1; acted=1
      fi
      ui_refresh && {
        if ui_has "추가 리워드" sub || ui_has "광고 시청" sub || ui_has "획득하기" sub; then
          tap $((W * 50 / 100)) $((H * 618 / 1000)); sleep 1
          ui_refresh && {
            if ui_has "추가 리워드" sub || ui_has "광고 시청" sub || ui_has "획득하기" sub; then
              tap $((W * 50 / 100)) $((H * 725 / 1000)); sleep 1
              ui_refresh && {
                if ui_has "광고 시청" sub || ui_has "획득하기" sub; then back; sleep 1; fi
              }
            fi
          }
        fi
      }
      dbg "pop=extra_reward_later"
    fi
    [ "$acted" = "1" ] || {
      # UI_OK=1 이어도 덤프에 '나중에'가 안 잡히는 팝업(예: KCP 본인인증)은 픽셀로 확인해 닫는다
      _ks=$(analyze_screen || true)
      if [ "$(scan_kcp "$_ks")" = "1" ]; then
        log INFO "KCP 본인인증 팝업(픽셀) → 나중에로 닫고 복귀"
        dismiss_kcp_modal || true
        recover_from_withdraw || true
        pass=$((pass + 1)); continue
      fi
      break
    }
    pass=$((pass + 1))
  done
  return 0
}

recover_wrong_screen() { # 잘못 들어간 화면에서 빠져나오기
  local kind sc k
  if ui_refresh; then
    on_rewards && return 0
    kind=$(wrong_screen_kind)
  else
    kind=""
  fi
  # 픽셀 판정(블라인드 포함): KCP 본인인증 팝업이면 먼저 '나중에'로 닫는다 — '계속'은 절대 누르지 않는다
  sc=$(analyze_screen || true)
  if [ "$(scan_kcp "$sc")" = "1" ]; then
    log WARN "KCP 본인인증 팝업 감지 → 나중에로 닫기"
    fb_send "KCP_MODAL_DETECT where=recover"
    dismiss_kcp_modal || true
    sc=$(analyze_screen || true)
    k=$(scan_kind "$sc")
    case "$k" in REWARD_MAIN|REWARD_SCROLL) return 0 ;; esac
    kind="withdraw"
  fi
  if [ -z "$kind" ] && [ "${UI_OK:-0}" = "1" ] && on_rewards; then return 0; fi
  case "$kind" in
    roulette|hit|eventdesc|terms|search|browser|withdraw)
      log WARN "화면 이탈($kind) → 뒤로가기"
      back; sleep 1
      ui_refresh || true
      if [ -n "$(wrong_screen_kind)" ] && ! on_rewards; then
        tap $((W * 70 / 1000)) $((H * 63 / 1000)); sleep 1   # 좌상단 ＜
      fi
      # 교환 센터에서 back 후에도 리워드가 아니면(팝업 잔존 등) 한 번 더 정리한다
      sc=$(analyze_screen || true)
      case "$(scan_kind "$sc")" in
        REWARD_MAIN|REWARD_SCROLL) ;;
        *)
          if [ "$kind" = "withdraw" ]; then
            if [ "$(scan_kcp "$sc")" = "1" ]; then dismiss_kcp_modal || true; fi
            recover_from_withdraw || true
          fi
          ;;
      esac
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------- 틱톡 복귀
is_ad_pkg() {
  local p="$1" x
  [ -z "$p" ] && return 1
  for x in $AD_PKGS; do [ "$p" = "$x" ] && return 0; done
  return 1
}

is_macro_idle_pkg() { # 강제종료 금지(백그라운드 유지) — 키보드 닫혀 있으면 틱톡으로 복귀
  case "$1" in
    com.arlosoft.macrodroid) return 0 ;;
  esac
  return 1
}

ensure_tiktok() { # 틱톡을 앞으로. 성공 시 0, 사용자 다른 앱 사용 중이면 2
  local fg i=0 _allow=""
  fg=$(fg_pkg)
  [ "$fg" = "$PKG" ] && return 0
  if is_ad_pkg "$fg"; then
    ash "am force-stop $fg" >/dev/null 2>&1 || true
    sleep 0.5
  elif is_macro_idle_pkg "$fg"; then
    if ime_open; then
      log INFO "자동화 앱($fg) 입력 중(키보드 열림) — 틱톡 전환 생략"
      return 2
    fi
    log INFO "자동화 앱($fg) 전면 — 강제종료 없이 틱톡 복귀"
    _allow=1
  elif [ -n "$fg" ] && [ "$fg" != "unknown" ] && [ "$fg" != "com.android.systemui" ] && ! is_launcher_pkg "$fg"; then
    log INFO "사용자 앱($fg) 사용 중 — 틱톡 강제 전환 생략"
    return 2
  fi
  ALLOW_LAUNCH="${_allow:-${ALLOW_LAUNCH:-0}}" launch_tiktok
  sleep 3
  while [ $i -lt 2 ]; do
    [ "$(fg_pkg)" = "$PKG" ] && return 0
    if [ "$_allow" = "1" ]; then
      ash "input keyevent 3" >/dev/null 2>&1 || true
    else
      back
    fi
    sleep 1
    ALLOW_LAUNCH="${_allow:-${ALLOW_LAUNCH:-0}}" launch_tiktok; sleep 2
    i=$((i + 1))
  done
  [ "$(fg_pkg)" = "$PKG" ] && return 0
  return 1
}

# ---------------------------------------------------------------- 화면/잠금
ensure_screen() { # 화면 켜짐·잠금 해제 보장. 실패 시 1
  local st fg
  st=$(wake_state)
  case "$st" in
    Awake) : ;;
    *)
      if [ "$WAKE" = "1" ]; then
        dbg "화면 꺼짐($st) → 깨우기"
        raw_key KEYCODE_WAKEUP
        sleep 1
      fi
      ;;
  esac
  # 잠금 검사는 화면을 방금 깨웠거나 포커스가 시스템UI/없음일 때만 (매회 호출 줄이기)
  fg=$(fg_pkg)
  # 알림창·퀵세팅이 앱 위에 떠 있으면 먼저 닫는다(12-16 4시간28분 정지 원인).
  # 닫히지 않으면 사용자가 알림을 보고 있는 것으로 보고 기다린 뒤, 5분이 지나면 그대로 진행한다.
  if is_shade_open; then
    if close_shade; then
      SHADE_FAIL_STREAK=0
      fg=$(fg_pkg)
    else
      SHADE_FAIL_STREAK=$(( ${SHADE_FAIL_STREAK:-0} + 1 ))
      log WARN "알림창이 닫히지 않음(streak=$SHADE_FAIL_STREAK) — 사용자 조작으로 보고 대기"
      fb_send "PAUSE user_shade streak=$SHADE_FAIL_STREAK"
      local _sw=0
      while is_shade_open; do
        [ -f "$STOP_FILE" ] && return 1
        sleep 3; _sw=$((_sw + 3))
        [ $((_sw % 60)) -eq 0 ] && log INFO "알림창 대기 ${_sw}초"
        [ "$_sw" -ge 300 ] && { log WARN "알림창이 5분째 열려 있음 — 그대로 진행"; break; }
      done
      SHADE_FAIL_STREAK=0
      fg=$(fg_pkg)
    fi
  fi
  case "${st}:${fg}" in
    Awake:com.ss.android.ugc.tiktok.lite)
      # 틱톡이 뒤에 있어도 포커스가 잠금해제 창(Bouncer)이면 잠긴 상태다
      case "$(focus_win)" in
        *Bouncer*|*Keyguard*) : ;;
        *) return 0 ;;
      esac
      ;;
    *)
      [ "$fg" = "com.android.systemui" ] || [ -z "$fg" ] || [ "$st" != "Awake" ] || return 0
      ;;
  esac
  if is_locked; then
    ash "wm dismiss-keyguard" >/dev/null 2>&1
    sleep 1
    if is_locked; then
      log WARN "잠금 화면입니다 (PIN/지문). 폰 잠금을 풀어 주세요 — 풀릴 때까지 대기"
      fb_send "PAUSE locked"
      local waited=0
      while is_locked; do
        [ -f "$STOP_FILE" ] && return 1
        sleep 5; waited=$((waited + 5))
        [ $((waited % 300)) -eq 0 ] && log INFO "잠금 대기 ${waited}초"
      done
      log INFO "잠금 해제됨 — 계속"
      fb_send "RESUME unlocked"
    fi
  fi
  return 0
}

stay_awake_on() {
  [ "$STAY_AWAKE" = "1" ] || return 0
  ORIG_STAYON=$(ash "settings get global stay_on_while_plugged_in" 2>/dev/null | tr -d '\r')
  case "$ORIG_STAYON" in ''|*[!0-9]*) ORIG_STAYON="" ;; esac
  ash "svc power stayon true" >/dev/null 2>&1
  dbg "stay awake on (원래값=${ORIG_STAYON:-모름})"
}

stay_awake_off() {
  [ "$STAY_AWAKE" = "1" ] || return 0
  ash "svc power stayon false" >/dev/null 2>&1
  if [ -n "$ORIG_STAYON" ] && [ "$ORIG_STAYON" != "0" ]; then
    ash "settings put global stay_on_while_plugged_in $ORIG_STAYON" >/dev/null 2>&1
  fi
  dbg "stay awake 원복 (=${ORIG_STAYON:-0})"
}

# ---------------------------------------------------------------- 리워드 흐름
scroll_content_up() { swipe $((W * 50 / 100)) $((H * 72 / 100)) $((W * 50 / 100)) $((H * 30 / 100)) 350; }
scroll_content_down() { swipe $((W * 50 / 100)) $((H * 30 / 100)) $((W * 50 / 100)) $((H * 72 / 100)) 350; }

tap_rewards_tab() {
  local line k
  for k in "포인트" "리워드" "혜택" "코인"; do
    line=$(ui_match "$k" exact 84 100 | head -1)
    [ -n "$line" ] && { tap_line "$line" && { dbg "pt_tab=$k"; return 0; }; }
  done
  for k in "포인트" "리워드" "혜택" "코인"; do
    line=$(ui_match "$k" sub 84 100 | head -1)
    [ -n "$line" ] && { tap_line "$line" && { dbg "pt_tab_sub=$k"; return 0; }; }
  done
  # 좌표 폴백 (1440x3120 실측 28.5%,95% = 하단 '포인트' 탭).
  # 12-16 실측: 옛 폴백 (30%,92%)은 탭 바 위 캡션·리포스트 바를 눌러 피드 설명·댓글창으로 샜다.
  tap $((W * 285 / 1000)) $((H * 95 / 100))
  dbg "pt_tab=coord"
  local _ft=0 _wt
  while [ "$_ft" -lt 2 ] && [ "$(fg_pkg)" != "$PKG" ]; do
    _ft=$((_ft + 1))
    log WARN "포인트 탭 후 앱 밖으로 나감 → 틱톡 복귀"
    fb_send "PT_TAB_RELAUNCH try=$_ft"
    ensure_tiktok || true
    # 0101a: 틱톡이 앞으로 올 때까지 잠깐 기다린다(못 오면 탭이 무효라 재시도 횟수만 늘었다)
    _wt=0
    while [ "$_wt" -lt 8 ] && [ "$(fg_pkg)" != "$PKG" ]; do sleep 0.5; _wt=$((_wt + 1)); done
    [ "$(fg_pkg)" = "$PKG" ] || break
    sleep 1.0
    tap $((W * 285 / 1000)) $((H * 95 / 100))
    sleep 1.5
  done
  return 0
}

# 현재 화면에서 20분 리워드/타임 혜택 수령 버튼 찾기
find_reward_btn_on_screen() {
  local line y_pct y_min y_max
  line=$(ui_match "포인트 받기" sub 0 100 | head -1)
  [ -n "$line" ] && { printf '%s\n' "$line"; return 0; }
  line=$(ui_match "타임 혜택" sub 0 100 | head -1)
  [ -z "$line" ] && line=$(ui_match "20분마다 찾아오는" sub 0 100 | head -1)
  if [ -n "$line" ]; then
    y_pct=$(( $(printf '%s' "$line" | cut -f3) * 100 / H ))
    y_min=$((y_pct - 3)); [ "$y_min" -lt 0 ] && y_min=0
    y_max=$((y_pct + 18)); [ "$y_max" -gt 100 ] && y_max=100
    line=$(ui_match "받기" exact "$y_min" "$y_max" | head -1)
    [ -n "$line" ] && { printf '%s\n' "$line"; return 0; }
  fi
  return 1
}

# 0=탭함 1=라벨은 있는데 버튼 없음(아직) 2=못 찾음
find_tap_reward_button() {
  local line saw=0 down i
  line=$(find_reward_btn_on_screen)
  [ -n "$line" ] && { tap_line "$line"; return 0; }
  if ui_has "20분마다 리워드" sub || ui_has "타임 혜택" sub || ui_has "20분마다 찾아오는" sub; then saw=1; fi
  down=$([ "$saw" = "1" ] && echo 2 || echo 4)
  i=0
  while [ "$i" -lt "$down" ]; do
    i=$((i + 1))
    ensure_tiktok || return 2
    close_popups
    scroll_content_up; sleep 1
    ui_refresh || continue
    line=$(find_reward_btn_on_screen)
    [ -n "$line" ] && { tap_line "$line"; return 0; }
    if ui_has "20분마다 리워드" sub || ui_has "타임 혜택" sub || ui_has "20분마다 찾아오는" sub; then saw=1; fi
  done
  [ "$saw" = "1" ] && return 1
  i=0
  while [ "$i" -lt 5 ]; do
    i=$((i + 1))
    ensure_tiktok || return 2
    scroll_content_down; sleep 1
    ui_refresh || continue
    line=$(find_reward_btn_on_screen)
    [ -n "$line" ] && { tap_line "$line"; return 0; }
    if ui_has "20분마다 리워드" sub || ui_has "타임 혜택" sub || ui_has "20분마다 찾아오는" sub; then
      swipe $((W * 50 / 100)) $((H * 72 / 100)) $((W * 50 / 100)) $((H * 45 / 100)) 300
      sleep 1; ui_refresh || continue
      line=$(find_reward_btn_on_screen)
      [ -n "$line" ] && { tap_line "$line"; return 0; }
      return 1
    fi
  done
  return 2
}

back_to_feed() {
  local i=0 line act sc k
  while [ "$i" -lt 3 ]; do
    sc=$(analyze_screen || true)
    if [ "$(scan_kcp "$sc")" = "1" ]; then
      kcp_guard "$sc" || true
      sc=$(analyze_screen || true)
    fi
    if ! ui_refresh_opt; then
      k=$(scan_kind "$sc")
      case "$k" in
        REWARD_MAIN|REWARD_SCROLL)
          tap $((W * 10 / 100)) $((H * 92 / 100)); sleep 2
          i=$((i + 1)); continue
          ;;
      esac
      act=$(fg_act)
      case "$act" in
        "$PKG"/*MainActivity*|"$PKG"/*SplashActivity*)
          # MainActivity/SplashActivity에서 무조건 back을 누르면 리워드/피드 메인 종료 → 홈 런처로 튕김(12-20~21 실측).
          # KCP/교환센터가 아닐 때는 하단 홈 탭을 눌러 피드로 복귀한다.
          tap $((W * 10 / 100)) $((H * 92 / 100)); sleep 2
          sc=$(analyze_screen || true)
          if [ "$(scan_kcp "$sc")" = "1" ]; then
            kcp_guard "$sc" || true
          fi
          ensure_tiktok; return 0
          ;;
        "$PKG"/*) back; sleep 1.2; i=$((i + 1)); continue ;;
        *) ensure_tiktok; return 0 ;;
      esac
    fi
    if on_rewards || [ -n "$(wrong_screen_kind)" ]; then
      if [ "$(wrong_screen_kind)" = "withdraw" ]; then
        back; sleep 1
        tap $((W * 70 / 1000)) $((H * 63 / 1000)); sleep 1
      fi
      # 홈 탭 글자 → 없으면 실측 좌표
      line=$(ui_match "홈" exact 84 100 | head -1)
      if [ -n "$line" ]; then tap_line "$line"; else tap $((W * 10 / 100)) $((H * 92 / 100)); fi
      sleep 2
    else
      return 0
    fi
    i=$((i + 1))
  done
  ui_refresh || return 0
  if on_rewards; then
    tap $((W * 10 / 100)) $((H * 92 / 100)); sleep 2
  fi
  return 0
}

# 하루 1회 내일 리워드 미리 예약하기 (리워드 화면에서 호출)
daily_reserve_flow() {
  [ "$DAILY_RESERVE" = "1" ] || return 0
  load_daily
  [ "$RESERVE_DONE" = "1" ] && return 0
  ui_refresh || return 0
  on_rewards || return 0

  local line y_pct y_min y_max
  line=$(ui_match "내일 리워드 미리 예약" sub 0 100 | head -1)
  [ -z "$line" ] && return 0
  y_pct=$(( $(printf '%s' "$line" | cut -f3) * 100 / H ))
  y_min=$((y_pct - 5)); [ "$y_min" -lt 0 ] && y_min=0
  y_max=$((y_pct + 18)); [ "$y_max" -gt 100 ] && y_max=100

  if ui_match "예약 완료" sub "$y_min" "$y_max" | head -1 | grep -q . || \
     ui_match "예약완료" sub "$y_min" "$y_max" | head -1 | grep -q .; then
    RESERVE_DONE=1; save_daily
    log INFO "내일 리워드 이미 예약됨"
    return 0
  fi

  line=$(ui_match "지금 예약하기" exact "$y_min" "$y_max" | head -1)
  [ -z "$line" ] && line=$(ui_match "예약하기" exact "$y_min" "$y_max" | head -1)
  if [ -n "$line" ]; then
    tap_line "$line"
    sleep 2
    close_popups
    RESERVE_DONE=1; save_daily
    log INFO "내일 리워드 미리 예약 완료"
    fb_send "RESERVE_OK"
  fi
  return 0
}

# 매일 광고 시청: 인자 [이번_최대_횟수] (기본 AD_PER_CYCLE)
# 반환: 0=성공/완료  1=사용자 이탈/중단/닫기 실패  2=버튼 없음(쿨다운)
daily_ads() {
  [ "$AD_MODE" = "off" ] && return 0
  load_daily
  # 앱 카드 수치가 진실 — 우리 카운터가 40이어도 앱이 0/40회면 다시 받는다
  [ "${UI_OK:-0}" = "1" ] && { ad_sync_from_app || true; }
  [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ] && return 0

  local batch_max="${1:-$AD_PER_CYCLE}"
  [ "$batch_max" -le 0 ] && return 0
  local n=0 line watched sc y_pct y_min y_max cur_cnt prev_cnt stuck_cnt=0 restarted=0

  while [ "$n" -lt "$batch_max" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; do
    [ -f "$STOP_FILE" ] && return 1
    ui_refresh || return 1
    on_rewards || return 1

    # '매일 광고' 카드 찾기 (없으면 아래로 최대 4회 스크롤)
    line=$(ui_match "매일 광고" sub 0 100 | head -1)
    sc=0
    while [ -z "$line" ] && [ "$sc" -lt 4 ]; do
      sc=$((sc + 1))
      ensure_tiktok || return 1
      scroll_content_up; sleep 1
      ui_refresh || break
      line=$(ui_match "매일 광고" sub 0 100 | head -1)
    done
    if [ -z "$line" ]; then
      dbg "매일 광고 섹션 없음"
      return 2
    fi

    # 카드 내 현재 0/40 수치 동기화 (구 UI: '광고 0/40', 신 UI: '(0/40회)')
    cur_cnt=$(printf '%s' "${UI_RAW:-}" | sed -n 's/.*광고 \([0-9][0-9]*\)\/40.*/\1/p' | head -1)
    [ -z "$cur_cnt" ] && cur_cnt=$(printf '%s' "${UI_RAW:-}" | sed -n 's/.*매일 광고 시청하기(\([0-9][0-9]*\)\/40회).*/\1/p' | head -1)
    if [ -n "$cur_cnt" ] 2>/dev/null; then
      ADS_TODAY="$cur_cnt"; save_daily
    fi
    prev_cnt="$ADS_TODAY"

    y_pct=$(( $(printf '%s' "$line" | cut -f3) * 100 / H ))
    y_min=$y_pct; [ "$y_min" -lt 0 ] && y_min=0
    y_max=$((y_pct + 22)); [ "$y_max" -gt 100 ] && y_max=100

    # 카드 내 완료 여부 확인 (위 카드의 '미션 완료' 오탐 방지를 위해 40/40만 확인)
    if ui_match "40/40" sub "$y_min" "$y_max" | head -1 | grep -q .; then
      ADS_TODAY="$DAILY_AD_MAX"; save_daily
      log INFO "오늘 매일 광고 ${DAILY_AD_MAX}/${DAILY_AD_MAX} 완료"
      fb_send "AD_DAILY_FULL today=$ADS_TODAY/$DAILY_AD_MAX"
      return 0
    fi

    # 같은 카드 안의 '시청' 또는 '시작' 버튼 찾기 (하단에 걸쳐 잘렸으면 1회 더 스크롤)
    line=$(ui_match "시청" exact "$y_min" "$y_max" | head -1)
    [ -z "$line" ] && line=$(ui_match "시작" exact "$y_min" "$y_max" | head -1)
    if [ -z "$line" ]; then
      scroll_content_up; sleep 1
      ui_refresh || return 1
      line=$(ui_match "매일 광고" sub 0 100 | head -1)
      if [ -n "$line" ]; then
        y_pct=$(( $(printf '%s' "$line" | cut -f3) * 100 / H ))
        y_min=$((y_pct - 5)); [ "$y_min" -lt 0 ] && y_min=0
        y_max=$((y_pct + 24)); [ "$y_max" -gt 100 ] && y_max=100
        line=$(ui_match "시청" exact "$y_min" "$y_max" | head -1)
        [ -z "$line" ] && line=$(ui_match "시작" exact "$y_min" "$y_max" | head -1)
      fi
    fi
    if [ -z "$line" ]; then
      log INFO "매일 광고 시청 버튼 없음(쿨다운 가능) — 현재 ${ADS_TODAY}/${DAILY_AD_MAX}"
      fb_send "AD_NO_BTN today=$ADS_TODAY/$DAILY_AD_MAX"
      return 2
    fi

    n=$((n + 1))
    tap_line "$line"
    log INFO "매일 광고 시청 시작 (${ADS_TODAY}→$((ADS_TODAY + 1))/${DAILY_AD_MAX}, ${AD_WATCH}초 대기)"
    fb_send "AD_START n=$((ADS_TODAY + 1))/$DAILY_AD_MAX"
    AD_TRIES=$((AD_TRIES + 1))

    watched=0
    while [ "$watched" -lt "$AD_WATCH" ]; do
      [ -f "$STOP_FILE" ] && return 1
      sleep 3; watched=$((watched + 3))
      local fg; fg=$(fg_pkg)
      if [ "$fg" != "$PKG" ]; then
        if is_ad_pkg "$fg"; then
          BOUNCES=$((BOUNCES + 1))
          log WARN "광고 중 외부앱($fg) → 틱톡 복귀"
          fb_send "AD_BOUNCE pkg=$fg where=ad"
          ensure_tiktok || return 1
          sleep 2
          continue
        fi
        log WARN "광고 중 다른 앱($fg) → 광고 중단"
        return 1
      fi
      # 9초 이후 리워드 화면으로 이미 돌아왔으면 조기 종료, 흰 화면 지속 시 조기 탈출
      if [ "$watched" -ge 9 ] && ui_refresh; then
        if on_rewards; then
          break
        fi
        local ad_sig; ad_sig=$(ui_sig)
        if [ -z "$ad_sig" ] || [ "$ad_sig" = "0/" ]; then
          if [ "$watched" -ge 12 ]; then
            log WARN "광고 중 흰 화면 지속(${watched}초) → 조기 복귀"
            fb_send "AD_WHITE_SCREEN t=${watched}s"
            break
          fi
        fi
      fi
    done

    # 광고 닫기 및 리워드 화면 복귀 확인 (최대 6회: X좌표 폴백 + back 조합)
    local retry=0
    while [ "$retry" -lt 6 ]; do
      close_popups
      ui_refresh || true
      on_rewards && break
      retry=$((retry + 1))
      case "$retry" in
        1)
          tap $((W * 92 / 100)) $((H * 74 / 1000))
          sleep 1.5
          ;;
        2)
          tap $((W * 93 / 100)) $((H * 55 / 1000))
          sleep 1.5
          ;;
        *)
          back; sleep 1.5
          ;;
      esac
    done

    if on_rewards; then
      cur_cnt=$(printf '%s' "${UI_RAW:-}" | sed -n 's/.*광고 \([0-9][0-9]*\)\/40.*/\1/p' | head -1)
      if [ -n "$cur_cnt" ] && [ "$cur_cnt" -le "$prev_cnt" ] 2>/dev/null; then
        stuck_cnt=$((stuck_cnt + 1))
        log WARN "광고 후 카운트 변화 없음 (${cur_cnt}/40, stuck=$stuck_cnt)"
        fb_send "AD_NO_PROGRESS cnt=$cur_cnt stuck=$stuck_cnt"
        if [ "$stuck_cnt" -ge 2 ]; then
          if [ "$restarted" -eq 0 ]; then
            restarted=1
            stuck_cnt=0
            log WARN "광고 미진행 반복 → 틱톡 앱 강제 재시작"
            fb_send "FORCE_RESTART reason=ad_white_or_stuck"
            A shell am force-stop "$PKG" >/dev/null 2>&1 || true
            sleep 2
            launch_tiktok; sleep 4
            tap_rewards_tab; sleep 3; close_popups
            continue
          fi
          log WARN "재시작 후에도 광고 미진행 → 대기 전환"
          return 2
        fi
      else
        stuck_cnt=0
        if [ -n "$cur_cnt" ] 2>/dev/null; then
          ADS_TODAY="$cur_cnt"
        else
          ADS_TODAY=$((ADS_TODAY + 1))
        fi
        save_daily
        log INFO "매일 광고 완료 (${ADS_TODAY}/${DAILY_AD_MAX})"
        fb_send "AD_DONE today=$ADS_TODAY/$DAILY_AD_MAX"
        blind_bsf_reset   # 0101a: 광고 완료 = 진행 회복이므로 BLIND_SCAN_FAIL 연속 횟수 초기화
        AD_OKS=$((AD_OKS + 1))
      fi
    else
      log WARN "광고 닫기 실패 → 틱톡 앱 강제 재시작"
      fb_send "AD_FAIL_RESTART today=$ADS_TODAY/$DAILY_AD_MAX"
      A shell am force-stop "$PKG" >/dev/null 2>&1 || true
      sleep 2
      launch_tiktok; sleep 3
      return 1
    fi
  done
  return 0
}

# 하루 1회 출석체크 (리워드 화면에서 호출)
daily_checkin_flow() {
  [ "$DAILY_CHECKIN" = "1" ] || return 0
  load_daily
  [ "$CHECKIN_DONE" = "1" ] && return 0
  ui_refresh || return 0
  on_rewards || return 0

  if ui_has_any "오늘 출석 완료" "출석 완료" "출석완료"; then
    CHECKIN_DONE=1; save_daily
    log INFO "오늘 출석체크 이미 완료됨"
    fb_send "CHECKIN_ALREADY"
    return 0
  fi

  local line="" i=0 k c_line c_y c_min c_max
  for k in "출석하기" "출석 체크" "출석체크" "출석 받기"; do
    line=$(ui_match "$k" exact 0 100 | head -1)
    [ -n "$line" ] && break
  done
  if [ -z "$line" ]; then
    c_line=$(ui_match "연속 출석" sub 0 100 | head -1)
    if [ -n "$c_line" ]; then
      c_y=$(( $(printf '%s' "$c_line" | cut -f3) * 100 / H ))
      c_min=$((c_y - 3)); [ "$c_min" -lt 0 ] && c_min=0
      c_max=$((c_y + 18)); [ "$c_max" -gt 100 ] && c_max=100
      line=$(ui_match "받기" exact "$c_min" "$c_max" | head -1)
    fi
  fi
  if [ -z "$line" ]; then
    while [ "$i" -lt 3 ]; do
      i=$((i + 1))
      ensure_tiktok || return 1
      scroll_content_up; sleep 1
      ui_refresh || continue
      if ui_has_any "오늘 출석 완료" "출석 완료" "출석완료"; then
        CHECKIN_DONE=1; save_daily
        log INFO "오늘 출석체크 이미 완료됨"
        fb_send "CHECKIN_ALREADY"
        return 0
      fi
      for k in "출석하기" "출석 체크" "출석체크" "출석 받기"; do
        line=$(ui_match "$k" exact 0 100 | head -1)
        [ -n "$line" ] && break
      done
      [ -n "$line" ] && break
    done
  fi

  if [ -n "$line" ]; then
    tap_line "$line"
    sleep 2
    close_popups
    CHECKIN_DONE=1; save_daily
    log INFO "오늘 출석체크 완료"
    fb_send "CHECKIN_OK src=page"
    if [ "$i" -gt 0 ]; then
      local j=0
      while [ "$j" -lt "$i" ]; do scroll_content_down; sleep 1; j=$((j + 1)); done
    fi
    return 0
  fi
  dbg "출석 버튼 미발견 — 오늘 출석 카드 없음으로 완료 처리"
  CHECKIN_DONE=1; save_daily
  if [ "$i" -gt 0 ]; then
    local j=0
    while [ "$j" -lt "$i" ]; do scroll_content_down; sleep 1; j=$((j + 1)); done
  fi
  return 0
}

# ---------------------------------------------------------------- 글자(=앱 카드) 기반 미션
# 앱 화면 글자가 진행 수치의 진실이다. 픽셀 슬롯 순서는 카드가 바뀔 때마다 틀리므로
# 수치·버튼은 글자로 찾고, 픽셀은 '이게 리워드 화면인가/광고인가' 판정에만 쓴다.
TEXT_PASS_TS=0
TEXT_PASS_CLAIMED=0
BONUS_AD_TS=0

# ui_pair <글자조각> [ymin%] [ymax%] → "N MAX" (그 글자가 든 텍스트의 첫 'N/M' 쌍)
ui_pair() {
  local q="$1" ymin="${2:-0}" ymax="${3:-100}" t
  [ -n "$UI_TABLE" ] && [ -n "$AWK" ] || return 1
  t=$(printf '%s\n' "$UI_TABLE" | $AWK -F'\t' -v q="$q" -v ymin="$ymin" -v ymax="$ymax" -v H="${H:-1000}" '
    index($2, q) > 0 {
      b = $4; if (b == "") next
      gsub(/[][]/, " ", b); gsub(/,/, " ", b); gsub(/ +/, " ", b); split(b, p, " ")
      if (p[4] == "") next
      cy = int((p[2] + p[4]) / 2); r = (cy * 100) / H
      if (r < ymin || r > ymax) next
      print $2; exit
    }')
  [ -n "$t" ] || return 1
  printf '%s' "$t" | sed -n 's/.*\(^\|[^0-9]\)\([0-9][0-9]*\)[^0-9]*\/[[:space:]]*\([0-9][0-9]*\).*/\2 \3/p'
}

# 카드 제목 아래(같은 카드 안)의 'N/M' 수치를 읽는다 — 글자가 여러 노드로 나뉘어도 찾는다
ui_pair_below() { # ui_pair_below "<제목조각>" [offset%] → "N MAX"
  local q="$1" off="${2:-18}" line ty t ymin ymax
  [ -n "$UI_TABLE" ] && [ -n "$AWK" ] || return 1
  line=$(ui_match "$q" sub 0 100 | head -1)
  [ -n "$line" ] || return 1
  ty=$(printf '%s' "$line" | cut -f3)
  ymin=$(( ty * 100 / H - 2 )); [ "$ymin" -lt 0 ] && ymin=0
  ymax=$(( ty * 100 / H + off )); [ "$ymax" -gt 100 ] && ymax=100
  t=$(printf '%s\n' "$UI_TABLE" | $AWK -F'\t' -v ymin="$ymin" -v ymax="$ymax" -v H="${H:-1000}" '
    $2 ~ /[0-9]+\/[0-9]+/ {
      b = $4; if (b == "") next
      gsub(/[][]/, " ", b); gsub(/,/, " ", b); gsub(/ +/, " ", b); split(b, p, " ")
      if (p[4] == "") next
      cy = int((p[2] + p[4]) / 2); r = (cy * 100) / H
      if (r < ymin || r > ymax) next
      print $2; exit
    }')
  [ -n "$t" ] || return 1
  printf '%s' "$t" | sed -n 's/.*\(^\|[^0-9]\)\([0-9][0-9]*\)[^0-9]*\/[[:space:]]*\([0-9][0-9]*\).*/\2 \3/p'
}

# ── 포인트 잔액 파싱 (2026-12-28 1228a) ──────────────────────────────
# 리워드(포인트) 화면 UI 표에서 잔액을 읽는다. 추가 화면 전환·탭 없이 이미 떠 있는 UI_TABLE 만 본다.
#   사용: parse_points_balance ["$UI_TABLE"] [W] [H]
#   출력: bal=<숫자> unit=<P|KRW> src=<top_pill|top_split|currency|label>  (잔액 노드가 없으면 출력 없이 1)
#   1) top_pill : 최상단 우측 알약의 숫자 노드 — 실기기 화면(12-28 01:30)은 우상단에 "P 12,969 >" 로 보인다
#   2) top_split: 같은 줄에 한 글자씩(오도미터) 놓인 숫자·쉼표 노드를 x 순으로 이어 붙임
#                 (12-04 실기기 덤프: 보유 포인트 / 5 / , / 5 / 9 / 2 / = / ₩ / 5 / , / 5 / 9 / 2)
#   3) currency : 상단 25% 안의 "₩12,969"·"12,969원"·"P 12,969" 처럼 단위가 붙은 글자
#   4) label    : '보유 포인트'·'내 포인트' 라벨 바로 뒤에 이어지는 숫자/쉼표 토큰
parse_points_balance() {
  local table="${1:-$UI_TABLE}" w="${2:-${W:-1440}}" h="${3:-${H:-3120}}"
  [ -n "$table" ] && [ -n "$AWK" ] || return 1
  case "$w" in ''|*[!0-9]*) w=1440 ;; esac
  case "$h" in ''|*[!0-9]*) h=3120 ;; esac
  printf '%s\n' "$table" | $AWK -F'\t' -v W="$w" -v H="$h" '
    function trim(s) { gsub(/^ +| +$/, "", s); return s }
    function nocomma(s) { gsub(/,/, "", s); return s }
    BEGIN { n = 0 }
    {
      t = $2; d = $3; b = $4
      if (b == "") next
      gsub(/[][]/, " ", b); gsub(/,/, " ", b); gsub(/ +/, " ", b); split(b, p, " ")
      if (p[4] == "") next
      n++; TX[n] = t; DS[n] = d
      X1[n] = p[1] + 0; Y1[n] = p[2] + 0; X2[n] = p[3] + 0; Y2[n] = p[4] + 0
      CX[n] = int((X1[n] + X2[n]) / 2); CY[n] = int((Y1[n] + Y2[n]) / 2)
    }
    END {
      if (n == 0) exit 1
      # 2) 최상단의 한 글자씩 나뉜 숫자(오도미터) 먼저 — 한 글자 노드가 top_pill 로 오인되지 않게
      bestlen = 0
      for (i = 1; i <= n; i++) {
        if (USED[i]) continue
        if (CY[i] * 100 / H > 14) continue
        s = trim(TX[i]); if (s == "") s = trim(DS[i])
        if (s !~ /^[0-9]$/ && s != ",") continue
        cnt = 0; gx = 0
        for (j = 1; j <= n; j++) {
          if (USED[j]) continue
          if (CY[j] * 100 / H > 14) continue
          s2 = trim(TX[j]); if (s2 == "") s2 = trim(DS[j])
          if (s2 !~ /^[0-9]$/ && s2 != ",") continue
          if (CY[j] - CY[i] > 45 || CY[i] - CY[j] > 45) continue
          cnt++; G[cnt] = j; gx += CX[j]
        }
        for (a = 2; a <= cnt; a++) {
          k = G[a]
          for (b = a - 1; b >= 1 && X1[G[b]] > X1[k]; b--) G[b + 1] = G[b]
          G[b + 1] = k
        }
        sval = ""
        for (a = 1; a <= cnt; a++) {
          s2 = trim(TX[G[a]]); if (s2 == "") s2 = trim(DS[G[a]])
          sval = sval s2
        }
        for (a = 1; a <= cnt; a++) USED[G[a]] = 1
        if (cnt == 0) continue
        if ((gx / cnt) * 100 / W < 55) continue
        num = nocomma(sval)
        if (sval ~ /^[0-9][0-9,]*$/ && length(num) >= 2 && length(num) <= 9 && length(num) > bestlen) {
          bestlen = length(num); BV = num; BU = "P"
        }
      }
      if (bestlen > 0) { printf "bal=%s unit=%s src=top_split\n", BV, BU; exit 0 }

      # 1) 최상단 우측 알약의 숫자 노드 (예: "12,969", "P 12,969", "12,969 포인트")
      hit = 0
      for (i = 1; i <= n; i++) {
        if (CY[i] * 100 / H > 14) continue
        if (CX[i] * 100 / W < 55) continue
        s = TX[i]; if (s == "") s = DS[i]
        s = trim(s)
        if (s == "") continue
        u = ""; q = s
        if (index(q, "₩") || q ~ /원$/) u = "KRW"
        else if (q ~ /[Pp]/ || index(q, "포인트")) u = "P"
        gsub(/포인트/, "", q)
        gsub(/[₩원Pp<>›» ]/, "", q)
        if (q !~ /^[0-9][0-9,]*$/) continue
        num = nocomma(q)
        if (length(num) < 1 || length(num) > 9) continue
        if (!hit || CY[i] < CY[hit]) { hit = i; BV = num; BU = (u == "" ? "P" : u) }
      }
      if (hit) { printf "bal=%s unit=%s src=top_pill\n", BV, BU; exit 0 }

      # 3) 상단 25% 안의 단위 붙은 금액 글자
      hit = 0
      for (i = 1; i <= n; i++) {
        if (CY[i] * 100 / H > 25) continue
        s = trim(TX[i]); sd = trim(DS[i]); cand = ""; q = ""
        if (s ~ /^[Pp] ?[0-9][0-9,]*$/ || s ~ /^[0-9][0-9,]* ?[Pp]$/) { cand = "P"; q = s }
        else if (sd ~ /^[Pp] ?[0-9][0-9,]*$/ || sd ~ /^[0-9][0-9,]* ?[Pp]$/) { cand = "P"; q = sd }
        else if (s ~ /^₩ ?[0-9][0-9,]*$/ || s ~ /^[0-9][0-9,]* ?원$/) { cand = "KRW"; q = s }
        else if (sd ~ /^₩ ?[0-9][0-9,]*$/ || sd ~ /^[0-9][0-9,]* ?원$/) { cand = "KRW"; q = sd }
        if (cand == "") continue
        gsub(/[^0-9,]/, "", q)
        num = nocomma(q)
        if (length(num) < 1 || length(num) > 9) continue
        if (!hit || CY[i] < CY[hit]) { hit = i; BV = num; BU = cand }
      }
      if (hit) { printf "bal=%s unit=%s src=currency\n", BV, BU; exit 0 }

      # 4) 보유 포인트·내 포인트 라벨 뒤의 숫자 토큰 (구 UI: 5 / , / 5 / 9 / 2)
      lbl = 0
      for (i = 1; i <= n; i++) {
        s = TX[i]; sd = DS[i]
        if (index(s, "보유 포인트") || index(sd, "보유 포인트") || index(s, "보유포인트") || index(sd, "보유포인트") || index(s, "내 포인트") || index(sd, "내 포인트")) { lbl = i; break }
      }
      if (lbl) {
        out = ""; started = 0; unit = ""
        for (j = lbl + 1; j <= n && j <= lbl + 40; j++) {
          s = trim(TX[j]); if (s == "") s = trim(DS[j])
          if (s == "") continue
          if (s == "=") { if (started) break; else continue }
          if (s == "₩") { if (!started) unit = "KRW"; continue }
          if (s == "원" || s == "P" || s == "p") { if (started) break; else continue }
          if (s ~ /^[0-9]$/ || s == ",") { out = out s; started = 1; continue }
          if (s ~ /^[0-9][0-9,]*$/) { if (!started) { out = s; started = 1; continue } else break }
          if (started) break
        }
        num = nocomma(out)
        if (num ~ /^[0-9]+$/ && length(num) >= 2 && length(num) <= 9) {
          printf "bal=%s unit=%s src=label\n", num, (unit == "" ? "P" : unit); exit 0
        }
      }
      exit 1
    }' 2>/dev/null
}

# 이미 확보된 UI_TABLE(리워드 화면)에서 잔액을 읽어 POINTS_BALANCE 로그·일일 상태에 남긴다 — 1228a
#   로그는 당일 최초 / 값·단위 변화 / POINTS_LOG_EVERY(기본 1시간) 경과 중 하나일 때만 남긴다(폭주 방지).
#   delta = 당일 최초 잔액 대비 증감 (같은 단위일 때만).
points_balance_sync() {
  [ "${POINTS_BAL_LOG:-1}" = "1" ] || return 0
  [ "${UI_OK:-0}" = "1" ] || return 1
  [ -n "$UI_TABLE" ] || return 1
  on_rewards || return 1
  load_daily
  local res bal unit src prev changed=0 delta="" now lf lb lu lt lday today need=0
  res=$(parse_points_balance "$UI_TABLE" "${W:-1440}" "${H:-3120}" 2>/dev/null) || return 1
  bal=${res#*bal=}; bal=${bal%% *}
  unit=$(printf '%s' "$res" | sed -n 's/.*unit=\([A-Z]*\).*/\1/p')
  src=$(printf '%s' "$res" | sed -n 's/.*src=\([a-z_]*\).*/\1/p')
  case "$bal" in ''|*[!0-9]*) return 1 ;; esac
  case "$unit" in P|KRW) : ;; *) unit="UNKNOWN" ;; esac
  # 단위가 바뀌면(P↔KRW) 같은 기준으로 빼지 않는다 — 당일 기준을 다시 잡는다
  if [ -n "$POINTS_UNIT" ] && [ "$POINTS_UNIT" != "$unit" ]; then
    POINTS_DAY_START=""; POINTS_LAST=""; changed=1
  fi
  prev="$POINTS_LAST"
  [ -n "$POINTS_DAY_START" ] || { POINTS_DAY_START="$bal"; changed=1; }
  [ "$prev" = "$bal" ] || changed=1
  [ "$POINTS_UNIT" = "$unit" ] || changed=1
  POINTS_LAST="$bal"; POINTS_UNIT="$unit"
  case "$POINTS_DAY_START" in ''|*[!0-9]*) : ;; *) delta=$(( bal - POINTS_DAY_START )) ;; esac
  now=$(now_s)
  today=$(date '+%Y%m%d')
  lf="$STATE_DIR/points_log_state"
  lb=""; lu=""; lt=0; lday=""
  if [ -r "$lf" ]; then
    lb=$(sed -n 's/^BAL=//p' "$lf" | tail -1)
    lu=$(sed -n 's/^UNIT=//p' "$lf" | tail -1)
    lt=$(sed -n 's/^TS=//p' "$lf" | tail -1)
    lday=$(sed -n 's/^DAY=//p' "$lf" | tail -1)
    case "$lt" in ''|*[!0-9]*) lt=0 ;; esac
  fi
  [ "$bal" != "$lb" ] || [ "$unit" != "$lu" ] && need=1
  [ "$lday" != "$today" ] && need=1
  [ "$lt" -eq 0 ] && need=1
  [ $(( now - lt )) -ge "${POINTS_LOG_EVERY:-3600}" ] && need=1
  if [ "$need" = "1" ]; then
    local _dtxt=""
    [ -n "$delta" ] && if [ "$delta" -ge 0 ]; then _dtxt=" delta=+${delta}"; else _dtxt=" delta=${delta}"; fi
    log INFO "POINTS_BALANCE bal=$bal unit=$unit src=$src${_dtxt}"
    fb_send "POINTS_BALANCE bal=$bal unit=$unit src=$src${_dtxt}"
    mkdir -p "$STATE_DIR" 2>/dev/null
    printf 'BAL=%s\nUNIT=%s\nTS=%s\nDAY=%s\n' "$bal" "$unit" "$now" "$today" >"$lf.tmp.$$" 2>/dev/null && mv -f "$lf.tmp.$$" "$lf" 2>/dev/null
  fi
  [ "$changed" = "1" ] && save_daily
  return 0
}

# 앱 카드의 (N/40회)를 읽어 ADS_TODAY 를 앱 값으로 맞춘다.
# 12-13: 우리 카운터는 40/40인데 앱 카드는 0/40회로 리셋돼 있어 하루치 광고를 통째로 놓쳤다.
ad_sync_from_app() {
  local pair n mx
  load_daily
  pair=$(ui_pair_below "매일 광고" 24) || pair=$(ui_pair "광고 시청하기") || pair=$(ui_pair "/40회") || return 1
  n=${pair% *}; mx=${pair#* }
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  case "$mx" in ''|*[!0-9]*|0) mx="$DAILY_AD_MAX" ;; esac
  [ "$mx" -ge 5 ] && [ "$mx" -le 200 ] || return 1
  if [ "$n" -ne "$ADS_TODAY" ]; then
    log INFO "앱 광고 카운터 동기화 ${ADS_TODAY}→${n}/${mx}"
    fb_send "AD_SYNC app=$n/$mx was=$ADS_TODAY"
    ADS_TODAY="$n"; save_daily
  fi
  AD_FULL_APP=$([ "$n" -ge "$mx" ] && echo 1 || echo 0)
  return 0
}

# 앱 카드의 '현재 N/10번 놓았어요'를 읽어 REWARDS_TODAY 를 앱 값으로 맞춘다.
reward_sync_from_app() {
  local pair n mx
  load_daily
  pair=$(ui_pair_below "20분마다 찾아오는" 20) || pair=$(ui_pair_below "타임 혜택" 20) || pair=$(ui_pair "번 놓았어요") || return 1
  n=${pair% *}; mx=${pair#* }
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  case "$mx" in ''|*[!0-9]*|0) return 1 ;; esac
  [ "$mx" -ge 2 ] && [ "$mx" -le 24 ] || return 1
  REWARD_APP_MAX="$mx"
  if [ "$n" -ne "$REWARDS_TODAY" ]; then
    log INFO "앱 20분 리워드 동기화 ${REWARDS_TODAY}→${n}/${mx}"
    fb_send "REWARD_SYNC app=$n/$mx was=$REWARDS_TODAY"
    REWARDS_TODAY="$n"; save_daily
  fi
  return 0
}

# 20분 타임 혜택 '받기' — 카드 제목 기준으로 버튼을 찾아 누르고 앱 수치로 검증
claim_time_benefit() {
  local before after line i=0
  [ "${DAILY_REWARD_MAX:-0}" -gt 0 ] || return 1
  ui_refresh || return 1
  on_rewards || return 1
  reward_sync_from_app || true
  before="$REWARDS_TODAY"
  line=$(find_reward_btn_on_screen)
  while [ -z "$line" ] && [ "$i" -lt 3 ]; do
    i=$((i + 1))
    scroll_content_up; sleep 1.2
    ui_refresh || break
    on_rewards || break
    line=$(find_reward_btn_on_screen)
  done
  [ -n "$line" ] || { log INFO "타임혜택 받기 버튼 없음 texts=$(ui_texts)"; return 1; }
  tap_line "$line"; sleep 2
  close_popups
  ui_refresh || true
  reward_sync_from_app || true
  points_balance_sync || true   # 1228a: 수령 직후 잔액 읽기
  after="$REWARDS_TODAY"
  if [ "$after" = "$before" ]; then
    log INFO "20분 타임 혜택 탭함 — 앱 카운터 변화 미확인 (${after}/${DAILY_REWARD_MAX})"
    fb_send "REWARD_TAP_UNVERIFIED today=$after/$DAILY_REWARD_MAX"
  else
    REWARDS=$((REWARDS + 1))
    TEXT_PASS_CLAIMED=1
    log INFO "20분 타임 혜택 수령 (오늘 ${after}/${DAILY_REWARD_MAX})"
    fb_send "REWARD_OK src=text today=$after/$DAILY_REWARD_MAX n=$REWARDS"
  fi
  return 0
}

# 검색 결과 화면에서 한 번 검색하고 돌아온다
search_one_query() {
  [ -n "$W" ] && [ -n "$H" ] || return 1
  # 상단 검색 입력창을 눌러 포커스 → 키워드 입력 → 엔터
  tap $((W * 45 / 100)) $((H * 72 / 1000)); sleep 1
  ash "input text \"$SEARCH_WORD\"" >/dev/null 2>&1
  sleep 1
  key KEYCODE_ENTER
  sleep 3.5
  ui_refresh || return 1
  if ui_has "$SEARCH_WORD" sub 0 18; then return 0; fi
  if ui_has_any "동영상" "사용자" "사운드" "검색 결과"; then return 0; fi
  return 1
}

# 검색 화면에서 리워드 화면으로 복귀 (최대 5회 뒤로가기)
search_exit_to_rewards() {
  local i=0
  while [ "$i" -lt 5 ]; do
    i=$((i + 1))
    if ui_refresh && on_rewards; then return 0; fi
    back; sleep 1.4
  done
  ui_refresh && on_rewards
}

# 하루 '검색 6회' 미션 — 카드의 N/6 을 읽고, 앱이 올려줄 때만 다음 회차로 넘어간다
search6_flow() {
  [ "${SEARCH_MISSION:-1}" = "1" ] || return 0
  load_daily
  local title ty ymin ymax btn pair n mx i=0 fail=0 sc=0 nn
  ui_refresh || return 0
  on_rewards || return 0
  title=$(ui_match "오늘 검색 6회" sub 0 100 | head -1)
  while [ -z "$title" ] && [ "$sc" -lt 4 ]; do
    sc=$((sc + 1))
    scroll_content_up; sleep 1.2
    ui_refresh || break
    on_rewards || break
    title=$(ui_match "오늘 검색 6회" sub 0 100 | head -1)
  done
  [ -n "$title" ] || return 0
  ty=$(( $(printf '%s' "$title" | cut -f3) * 100 / H ))
  pair=$(ui_pair_below "오늘 검색 6회" 16) || pair=$(ui_pair "번 검색" "$((ty - 2))" "$((ty + 16))")
  [ -n "$pair" ] || pair="0 6"
  n=${pair% *}; mx=${pair#* }
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  case "$mx" in ''|*[!0-9]*|0) mx=6 ;; esac
  [ "$n" -eq "$SEARCH_DONE" ] || { SEARCH_DONE="$n"; save_daily; }
  [ "$n" -lt "$mx" ] || return 0
  log INFO "검색 미션 시작 (${n}/${mx})"
  while [ "$i" -lt "$mx" ] && [ "$n" -lt "$mx" ] && [ "$fail" -lt 2 ]; do
    [ -f "$STOP_FILE" ] && return 1
    i=$((i + 1))
    ui_refresh || break
    on_rewards || break
    title=$(ui_match "오늘 검색 6회" sub 0 100 | head -1)
    if [ -z "$title" ]; then
      scroll_content_up; sleep 1.2
      ui_refresh || break
      title=$(ui_match "오늘 검색 6회" sub 0 100 | head -1)
    fi
    [ -n "$title" ] || break
    ty=$(( $(printf '%s' "$title" | cut -f3) * 100 / H ))
    ymin=$((ty - 2)); [ "$ymin" -lt 0 ] && ymin=0
    ymax=$((ty + 16)); [ "$ymax" -gt 100 ] && ymax=100
    btn=$(ui_match "검색" exact "$ymin" "$ymax" | head -1)
    [ -n "$btn" ] || break
    tap_line "$btn"; sleep 3.5
    if ! search_one_query; then
      fail=$((fail + 1))
      log WARN "검색 미션 시도 실패 ($fail/2)"
      fb_send "SEARCH6_FAIL n=$n try=$i"
      search_exit_to_rewards || true
      continue
    fi
    search_exit_to_rewards || true
    ui_refresh || true
    title=$(ui_match "오늘 검색 6회" sub 0 100 | head -1)
    if [ -n "$title" ]; then
      ty=$(( $(printf '%s' "$title" | cut -f3) * 100 / H ))
      pair=$(ui_pair_below "오늘 검색 6회" 16) || pair=$(ui_pair "번 검색" "$((ty - 2))" "$((ty + 16))")
      if [ -n "$pair" ]; then
        nn=${pair% *}
        case "$nn" in ''|*[!0-9]*) nn="$n" ;; esac
        if [ "$nn" = "$n" ]; then fail=$((fail + 1)); else fail=0; n="$nn"; fi
      fi
    fi
    SEARCH_DONE="$n"; save_daily
    log INFO "검색 미션 ${n}/${mx}"
    fb_send "SEARCH6 n=$n/$mx"
  done
  if [ "$n" -ge "$mx" ]; then
    log INFO "오늘 검색 ${mx}회 미션 완료"
    fb_send "SEARCH6_DONE $n/$mx"
  fi
  return 0
}

# '광고 보면 추가 보상' — 시간당 1회, 카드에 시청하기가 살아 있을 때만
bonus_ad_flow() {
  [ "${BONUS_AD_MODE:-1}" = "1" ] || return 0
  [ "${AD_MODE:-on}" = "off" ] && return 0
  local now title ty btn sc=0 watched=3 fg
  now=$(now_s)
  [ $(( now - ${BONUS_AD_TS:-0} )) -lt 3600 ] && return 0
  ui_refresh || return 0
  on_rewards || return 0
  title=$(ui_match "광고 보면 추가 보상" sub 0 100 | head -1)
  while [ -z "$title" ] && [ "$sc" -lt 3 ]; do
    sc=$((sc + 1))
    scroll_content_up; sleep 1.2
    ui_refresh || break
    on_rewards || break
    title=$(ui_match "광고 보면 추가 보상" sub 0 100 | head -1)
  done
  [ -n "$title" ] || return 0
  ty=$(( $(printf '%s' "$title" | cut -f3) * 100 / H ))
  btn=$(ui_match "시청하기" exact "$ty" "$((ty + 20))" | head -1)
  [ -n "$btn" ] || return 0
  tap_line "$btn"
  log INFO "추가 보상 광고 시작"
  fb_send "BONUS_AD_START"
  while [ "$watched" -lt 45 ]; do
    [ -f "$STOP_FILE" ] && return 1
    sleep 3; watched=$((watched + 3))
    fg=$(fg_pkg)
    if [ "$fg" != "$PKG" ]; then
      if is_ad_pkg "$fg" || is_launcher_pkg "$fg"; then
        ensure_tiktok || return 1
        sleep 2
        continue
      fi
      return 1
    fi
    if [ "$watched" -ge 15 ] && ui_refresh && on_rewards; then break; fi
  done
  close_popups
  ensure_reward_main >/dev/null || true
  BONUS_AD_TS=$(now_s)
  log INFO "추가 보상 광고 처리 (${watched}초)"
  fb_send "BONUS_AD_DONE t=${watched}s"
  return 0
}

# 리워드 화면 한 바퀴: 앱 수치 동기화 → 출석 → 내일 예약 → 20분 혜택 → 검색 6회 → 시간당 추가 보상
# (60초 쿨다운: 같은 사이클에서 두 번 불려도 한 번만 돈다)
rewards_text_pass() {
  local now _t=0
  now=$(now_s)
  [ $(( now - ${TEXT_PASS_TS:-0} )) -lt 60 ] && return 0
  # 1229b: 리워드 화면은 덤프가 방금 실패했으면 곧바로 재시도하지 않는다(12초 타임아웃 반복 절감).
  #   UI 덤프가 실제로 되는 환경(UI_OK=1 또는 충분히 지난 뒤)이면 그대로 진행한다.
  if ! ui_refresh_opt; then
    return 0
  fi
  if ! on_rewards; then
    dbg "text_pass skip: not on rewards ($(ui_sig))"
    return 0
  fi
  points_balance_sync || true   # 1228a: 글자 덤프가 이미 확보된 리워드 화면에서 포인트 잔액 읽기
  TEXT_PASS_TS=$now
  TEXT_PASS_CLAIMED=0
  log INFO "텍스트 패스 시작 texts=$(ui_texts)"
  # 추천 리워드(출석·20분 혜택·내일 예약)가 화면에 오도록 페이지 위로 올린다
  while [ "$_t" -lt 3 ]; do
    _t=$((_t + 1))
    scroll_content_down; sleep 0.7
  done
  if ! ui_refresh; then log INFO "텍스트 패스: 덤프 실패"; return 0; fi
  if ! on_rewards; then log INFO "텍스트 패스: 리워드 아님 texts=$(ui_texts)"; return 0; fi
  if ! reward_sync_from_app; then
    fb_send "REWARD_SYNC_MISS texts=$(ui_texts)"
  fi
  if ! ad_sync_from_app; then
    fb_send "AD_SYNC_MISS texts=$(ui_texts)"
  fi
  daily_checkin_flow || true
  daily_reserve_flow || true
  claim_time_benefit || true
  bonus_ad_flow || true
  search6_flow || true
  return 0
}

is_blind_rewards_screen() {
  if [ "${UI_OK:-0}" = "1" ]; then
    if ui_has "홈" exact || ui_has "팔로잉" exact || ui_has "추천" exact || ui_has "친구" exact || ui_has "프로필" exact || ui_has "검색" exact; then
      return 1
    fi
  fi
  case "${UI_RAW:-}" in
    *"$PKG"*)
      case "$UI_RAW" in
        *"HorizontalScrollView"*"ScrollView"*|*"ScrollView"*"HorizontalScrollView"*) return 0 ;;
      esac
      ;;
  esac
  return 1
}

# 통합 PIL 화면 분석기: 1회 캡처로 화면종류·배너·주황/회색버튼·슬롯·해시·X버튼·모달CTA 판정
_analyze_png_py() {
  python3 - "$1" <<'PY' 2>/dev/null
import hashlib, sys
from PIL import Image

im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size

def is_orange(r, g, b):
    return (r > 215 and 50 <= g <= 135 and b < 55)

def is_gray_pill(r, g, b):
    return (175 <= r <= 235 and 175 <= g <= 235 and 175 <= b <= 235 and max(r, g, b) - min(r, g, b) <= 18)

def scan_col_runs(pred):
    bx1, bx2, bx3 = int(w * 0.78), int(w * 0.81), int(w * 0.85)
    runs, in_run, st = [], False, 0
    for y in range(int(h * 0.08), int(h * 0.90), 2):
        r1, g1, b1 = im.getpixel((bx1, y))
        r2, g2, b2 = im.getpixel((bx2, y))
        r3, g3, b3 = im.getpixel((bx3, y))
        ok = pred(r2, g2, b2) and pred(r1, g1, b1) and pred(r3, g3, b3)
        if ok and not in_run:
            in_run = True; st = y
        elif not ok and in_run:
            in_run = False
            if y - st >= 14:
                if runs and st - runs[-1][1] <= int(h * 0.025):
                    runs[-1] = (runs[-1][0], y)
                else:
                    runs.append((st, y))
    return [(a + b) // 2 for a, b in runs if int(h * 0.012) <= (b - a) <= int(h * 0.075)]

orange_btns = scan_col_runs(is_orange)
gray_btns = scan_col_runs(is_gray_pill)

# 야구공 하늘색 배너
mx = int(w * 0.22)
ban_y, in_ban, bst = -1, False, 0
for y in range(int(h * 0.35), int(h * 0.94), 3):
    r, g, b = im.getpixel((mx, y))
    ok = (r < 90 and g > 155 and b > 190)
    if ok and not in_ban:
        in_ban = True; bst = y
    elif not ok and in_ban:
        in_ban = False
        if y - bst >= 30 and ban_y < 0:
            ban_y = bst; break
if in_ban and int(h * 0.94) - bst >= 30 and ban_y < 0:
    ban_y = bst

# 슬롯(주황+회색) 정렬 및 간격 검증
all_slots = sorted([(y, "O") for y in orange_btns] + [(y, "G") for y in gray_btns], key=lambda x: x[0])
dedup_slots = []
for y, stype in all_slots:
    if dedup_slots and abs(y - dedup_slots[-1][0]) < int(h * 0.04):
        if stype == "O":
            dedup_slots[-1] = (y, "O")
    else:
        dedup_slots.append((y, stype))

# 딤드 모달 팝업 판정 (상단/하단 가장자리 어둡고 중앙 밝음)
edge_pts = []
for y in (int(h * 0.06), int(h * 0.94)):
    for x in (int(w * 0.10), int(w * 0.50), int(w * 0.90)):
        r, g, b = im.getpixel((x, y))
        edge_pts.append((r + g + b) // 3)
center_pts = []
for y in (int(h * 0.42), int(h * 0.52), int(h * 0.62)):
    for x in (int(w * 0.35), int(w * 0.50), int(w * 0.65)):
        r, g, b = im.getpixel((x, y))
        center_pts.append((r + g + b) // 3)
edge_avg = sum(edge_pts) // len(edge_pts)
center_avg = sum(center_pts) // len(center_pts)

# KCP 본인인증 팝업(출금 인증, 12-17 실측): 흰 카드 중앙의 분홍 '계속' 버튼(중심 49.8%,54.1%, rgb≈254,43,86)과
# 그 아래 회색 글자 '나중에'(중심 49.9%,59.9%). '계속'을 누르면 KCP 페이지로 나가므로 절대 누르지 않는다.
# 중심 샘플(52%)이 분홍 버튼에 걸려 min9<200 → MODALC=0 이 되므로 KIND 와 별개로 KCP=1 을 낸다.
kcp = 0
try:
    _pky = int(h * 541 / 1000)
    _pink = []
    for _pxr in (30, 50, 70):
        _r, _g, _b = im.getpixel((int(w * _pxr / 100), _pky))
        _pink.append(_r > 200 and _g < 120 and _b < 150 and (_r - _g) >= 100)
    _r1, _g1, _b1 = im.getpixel((int(w * 50 / 100), int(h * 47 / 100)))
    _r2, _g2, _b2 = im.getpixel((int(w * 50 / 100), int(h * 57 / 100)))
    _wht = ((_r1 + _g1 + _b1) // 3 >= 200) and ((_r2 + _g2 + _b2) // 3 >= 200)
    if edge_avg < 115 and all(_pink) and _wht:
        kcp = 1
except Exception:
    kcp = 0

# 12-18 실측: '광고 시청하고 획득하기' 모달에서 제목 글자 1개 점(0.65,0.42)이 스쳐 min9<200 으로 누락되던 문제 수정.
# 9개 중 7개 이상 밝은 카드 배경(>=200)이면 모달로 인정하되 KCP 팝업(kcp=1)은 제외한다.
bright_cnt = sum(1 for v in center_pts if v >= 200)
# 12-19 실측: '출석체크 미션 재도전'(y=0.38~0.56) 및 '슈팅 마블'(y=0.36~0.65, 하단 딤 y=0.70~) 등 중앙 모달 보완
small_modal_pts = [sum(im.getpixel((int(w * xf), int(h * yf)))[:3]) / 3 for yf in (0.39, 0.45, 0.50, 0.54) for xf in (0.25, 0.50, 0.75)]
small_below_lum = sum(im.getpixel((int(w * 0.50), int(h * 0.58)))[:3]) / 3
small_bot_dim = sum(im.getpixel((int(w * 0.50), int(h * 0.75)))[:3]) / 3
is_small_modal = (
    edge_avg < 105
    and kcp == 0
    and sum(1 for v in small_modal_pts if v >= 220) >= 9
    and (small_below_lum <= 120 or small_bot_dim <= 120)
)
modalc = 1 if ((bright_cnt >= 7 or is_small_modal) and kcp == 0) else 0
# 12-18 실측(2): '친구 초대하고 사이좋게 나눠 받기' 등 하단 바텀시트(상단 딤 60~165 + 하단 좌우 여백 흰색 >=235)도 POPUP_MODAL 로 분류한다.
top_dim_pts = [sum(im.getpixel((int(w * 0.50), int(h * yf)))[:3]) / 3 for yf in (0.20, 0.25, 0.30, 0.35)]
sheet_side_pts = [sum(im.getpixel((int(w * xf), int(h * yf)))[:3]) / 3 for yf in (0.60, 0.70, 0.80) for xf in (0.05, 0.95)]
is_sheet_modal = (
    kcp == 0
    and all(60 <= v <= 165 for v in top_dim_pts)
    and sum(1 for v in sheet_side_pts if v >= 235) >= 4
)
is_modal = (edge_avg < 105 and center_avg > edge_avg + 65 and modalc == 1) or is_small_modal or is_sheet_modal

# 화면 종류 판정 (실제 하늘색 배너가 보일 때만 REWARD_MAIN — 상단 원판/돼지저금통 오탐 방지)
kind = "AD_OR_SUB"
if is_modal:
    kind = "POPUP_MODAL"
elif ban_y > 0 and len([s for s in dedup_slots if s[0] < ban_y]) >= 2:
    kind = "REWARD_MAIN"
elif len(dedup_slots) >= 1:
    kind = "REWARD_SCROLL"

# 중앙 다운샘플 해시 (화면 변화 감지용)
small = im.crop((int(w * 0.15), int(h * 0.15), int(w * 0.85), int(h * 0.85))).resize((16, 16)).convert("L")
fhash = hashlib.md5(small.tobytes()).hexdigest()[:12]

# 상단 코너 X 닫기 아이콘 탐색
gray_im = im.convert("L")
best_x = None
for x0, x1, pen in [(int(w * 0.82), int(w * 0.98), 0), (int(w * 0.02), int(w * 0.18), 1000)]:
    y0, y1 = int(h * 0.02), int(h * 0.15)
    vals = [gray_im.getpixel((x, y)) for y in range(y0, y1, 4) for x in range(x0, x1, 4)]
    if not vals:
        continue
    vals.sort()
    med = vals[len(vals) // 2]
    pts = [(x, y) for y in range(y0, y1, 4) for x in range(x0, x1, 4) if abs(gray_im.getpixel((x, y)) - med) >= 42]
    if 6 <= len(pts) <= 280:
        cx = sum(p[0] for p in pts) // len(pts)
        cy = sum(p[1] for p in pts) // len(pts)
        score = len(pts) + pen
        if best_x is None or score < best_x[0]:
            best_x = (score, cx, cy)
close_xy = f"{best_x[1]},{best_x[2]}" if best_x else "none"

# 광고 화면 우상단 × (상태표시줄 아래, 검정 배경 위 흰 글리프)
adx = "none"; adbar = 0
abx0, abx1 = int(w * 0.86), int(w * 0.995)
aby0, aby1 = int(h * 0.045), int(h * 0.108)
apts = []; adark = 0; atot = 0
for yy in range(aby0, aby1, 3):
    for xx in range(abx0, abx1, 3):
        r, g, b = im.getpixel((xx, yy))
        lv = (r + g + b) // 3
        atot += 1
        if lv < 60:
            adark += 1
        elif lv >= 120:
            apts.append((xx, yy))
if atot and adark >= atot * 55 // 100:
    adbar = 1
    if 6 <= len(apts) <= 900:
        axs = [p[0] for p in apts]; ays = [p[1] for p in apts]
        if (max(axs) - min(axs)) <= w * 0.09 and (max(ays) - min(ays)) <= h * 0.05:
            adx = f"{sum(axs) // len(axs)},{sum(ays) // len(ays)}"

# 모달 하단 중앙의 작은 × (리워드를 받았어요 / 내일 다시 오세요 팝업) 탐지.
# 딤드 배경 위 밝은 글리프 덩어리만 채택하고, 주변 4방향 중 2곳 이상이 어두워야 한다.
close_c = "none"
if is_modal:
    cx0, cx1 = int(w * 0.44), int(w * 0.58)
    cy0, cy1 = int(h * 0.655), int(h * 0.755)
    step = max(2, int(w * 0.004))
    cpts = []
    for yy in range(cy0, cy1, step):
        # 모달 본문 흰색 행(0.35·0.65 모두 밝음)은 건너뛰어 하단 딤 영역의 ×만 채택
        if (sum(im.getpixel((int(w * 0.35), yy))[:3]) // 3 > 140
                and sum(im.getpixel((int(w * 0.65), yy))[:3]) // 3 > 140):
            continue
        for xx in range(cx0, cx1, step):
            r, g, b = im.getpixel((xx, yy))
            cpts.append((xx, yy, (r + g + b) // 3))
    if cpts:
        cavg = sum(p[2] for p in cpts) / len(cpts)
        cbright = [p for p in cpts if p[2] > cavg + 45]
        if cavg <= 90 and 6 <= len(cbright) <= 400:
            cmx = sum(p[0] for p in cbright) // len(cbright)
            cmy = sum(p[1] for p in cbright) // len(cbright)
            cnear = [p for p in cbright if abs(p[0] - cmx) < w * 0.02 and abs(p[1] - cmy) < h * 0.02]
            if len(cnear) >= 6:
                cbx = [p[0] for p in cnear]
                cby = [p[1] for p in cnear]
                cbw = (max(cbx) - min(cbx)) / w
                cbh = (max(cby) - min(cby)) / h
                if cbw <= 0.045 and cbh <= 0.03:
                    def _lv(xx, yy):
                        xx = max(0, min(w - 1, int(xx))); yy = max(0, min(h - 1, int(yy)))
                        r, g, b = im.getpixel((xx, yy))
                        return (r + g + b) // 3
                    _nb = [_lv(cmx - w * 0.05, cmy), _lv(cmx + w * 0.05, cmy),
                           _lv(cmx, cmy - h * 0.04), _lv(cmx, cmy + h * 0.04)]
                    if sum(1 for v in _nb if v < cavg + 20) >= 2:
                        close_c = f"{cmx},{cmy}"

# 카드 경계(흰색 띠) — x 4.2% 는 카드 안쪽(255), 배경은 회색(242)
cards = []
in_c = False; cst = 0
for y in range(int(h * 0.10), int(h * 0.90), 3):
    r, g, b = im.getpixel((int(w * 0.042), y))
    wht = (r >= 250 and g >= 250 and b >= 250)
    if wht and not in_c:
        in_c = True; cst = y
    elif (not wht) and in_c:
        in_c = False
        if y - cst >= int(h * 0.03):
            cards.append((cst, y))
cards_str = ",".join(f"{a}:{b}" for a, b in cards)

# 카드 안의 연한 회색 박스(내일 리워드 예약 카드의 '지금 예약하고 내일 받으세요')
gboxes = []
for _a, _b in cards:
    rows = 0
    for yy in range(_a, _b, 3):
        hit = 0
        for xx in (int(w * 0.20), int(w * 0.35), int(w * 0.50), int(w * 0.65)):
            r, g, b = im.getpixel((xx, yy))
            lv = (r + g + b) // 3
            if 243 <= lv <= 252:
                hit += 1
        if hit >= 2:
            rows += 1
    if rows * 3 >= int(h * 0.025):
        gboxes.append((_a, _b))
gbox_str = ",".join(f"{a}:{b}" for a, b in gboxes)
# 그림 카드(카드 안이 큰 이미지) — 배너 판정 대체 기준
imgc = []
for _a, _b in cards:
    _y0 = _a + (_b - _a) * 30 // 100
    _tot = 0; _col = 0
    for yy in range(_y0, _b, 16):
        for xx in range(int(w * 0.04), int(w * 0.96), 16):
            r, g, b = im.getpixel((xx, yy))
            _tot += 1
            if (r + g + b) // 3 >= 50 and (max(r, g, b) - min(r, g, b)) >= 45:
                _col += 1
    if _tot and _col * 100 // _tot >= 33 and (_b - _a) >= h * 12 // 100:
        imgc.append((_a, _b))
imgc_str = ",".join(f"{a}:{b}" for a, b in imgc)

# 예약 페이지 판별 신호 (DOTCHK: 포인트 예약 단계 체크 여부, BTNBLK: 아래 검은 긴 버튼)
_r, _g, _b = im.getpixel((int(w * 0.219), int(h * 0.727)))
dotchk = 1 if ((_r + _g + _b) // 3) >= 200 else 0
bdark = 0; btot = 0
for yy in range(int(h * 0.845), int(h * 0.875), 4):
    for xx in range(int(w * 0.30), int(w * 0.70), 8):
        r, g, b = im.getpixel((xx, yy))
        btot += 1
        if (r + g + b) // 3 < 60:
            bdark += 1
btnblk = 1 if (btot and bdark * 100 // btot >= 50) else 0


slots_str = ",".join(f"{y}:{t}" for y, t in dedup_slots)
btns_str = ",".join(str(y) for y in orange_btns)
grays_str = ",".join(str(y) for y in gray_btns)
print(f"KIND={kind} W={w} H={h} BANNER={ban_y} SLOTS={slots_str or 'none'} BTNS={btns_str} GRAYS={grays_str or 'none'} CARDS={cards_str or 'none'} GBOX={gbox_str or 'none'} IMGC={imgc_str or 'none'} HASH={fhash} CLOSE={close_xy} CLOSE_C={close_c} ADX={adx} ADBAR={adbar} MODALC={modalc} DOTCHK={dotchk} BTNBLK={btnblk} KCP={kcp}")
PY
}

# 순수 Python 표준 라이브러리 전용: .raw -> 1/3 축소 PNG 변환 + RTDB /images/tiktok_live.json 업로드
_raw_to_small_png_b64() {
  python3 - "$1" <<'PY' 2>/dev/null
import base64, struct, sys, zlib

with open(sys.argv[1], "rb") as f:
    hdr = f.read(12)
    if len(hdr) < 12:
        sys.exit(1)
    w, h, _ = struct.unpack("<III", hdr)
    if w < 200 or h < 400:
        sys.exit(1)
    data = f.read(w * h * 4)
    if len(data) < w * h * 4:
        sys.exit(1)

step = 3 if w >= 900 else 2
nw, nh = w // step, h // step
rows = bytearray()
row_stride = w * 4
for y in range(0, nh * step, step):
    rows.append(0)  # filter type 0
    base = y * row_stride
    for x in range(0, nw * step, step):
        off = base + x * 4
        rows.extend(data[off:off+3])

def png_chunk(ctype, payload):
    c = ctype + payload
    return struct.pack(">I", len(payload)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)

ihdr = struct.pack(">IIBBBBB", nw, nh, 8, 2, 0, 0, 0)
idat = zlib.compress(bytes(rows), 6)
png = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", idat) + png_chunk(b"IEND", b"")
print(base64.b64encode(png).decode("ascii"))
PY
}

fb_upload_live_screen() {
  [ "$FB_ON" = "1" ] || return 0
  local info="${1:-auto}" raw_local="$STATE_DIR/tk_sc.raw" png_local="$STATE_DIR/tk_sc.png" b64=""
  [ -n "$FB_TOKEN" ] || fb_login || return 0
  if [ -s "$raw_local" ]; then
    b64=$(_raw_to_small_png_b64 "$raw_local" || true)
  elif [ -s "$png_local" ] && python3 -c "import PIL" 2>/dev/null; then
    b64=$(python3 - "$png_local" <<'PY' 2>/dev/null
import base64, io, sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
im = im.resize((im.width // 3, im.height // 3))
buf = io.BytesIO()
im.save(buf, format="PNG", optimize=True)
print(base64.b64encode(buf.getvalue()).decode("ascii"))
PY
)
  fi
  [ -n "$b64" ] || return 0
  python3 - "$FB_DB/images/tiktok_live.json?auth=$FB_TOKEN" "$SID" "$info" "$b64" <<'PY' 2>/dev/null || true
import json, sys, time, urllib.request
url, sid, info, b64 = sys.argv[1:5]
payload = json.dumps({"png_b64": b64, "sid": sid, "info": info, "ts": int(time.time() * 1000)}).encode()
req = urllib.request.Request(url, data=payload, method="PUT", headers={"Content-Type": "application/json"})
urllib.request.urlopen(req, timeout=10).read()
PY
}

# 실측 캡처 업로드: 현재 $STATE_DIR/tk_sc.raw 를 1/3 PNG 로 /images/tk_probe_<label> 에 올린다.
# (광고 닫기 경로를 눈으로 확인할 때 쓴다 — probe 명령)
probe_upload() { # probe_upload <label>
  [ "$FB_ON" = "1" ] || return 0
  local label="$1" raw_local="$STATE_DIR/tk_sc.raw" b64=""
  [ -s "$raw_local" ] || return 0
  [ -n "$FB_TOKEN" ] || fb_login || return 0
  b64=$(_raw_to_small_png_b64 "$raw_local" || true)
  [ -n "$b64" ] || return 0
  python3 - "$FB_DB/images/tk_probe_$label.json?auth=$FB_TOKEN" "$SID" "$label" "$b64" <<'PY' 2>/dev/null || true
import json, sys, time, urllib.request
url, sid, info, b64 = sys.argv[1:5]
payload = json.dumps({"png_b64": b64, "sid": sid, "info": info, "ts": int(time.time() * 1000)}).encode()
req = urllib.request.Request(url, data=payload, method="PUT", headers={"Content-Type": "application/json"})
urllib.request.urlopen(req, timeout=15).read()
PY
}

# probe scan            — 지금 화면 1장 (분석값 + PNG 를 RTDB 로)
# probe ad [4,8,12,...] — 리워드에서 매일 광고 카드를 1회 탭하고 시점별로 캡처·분석(닫기 UI 실측)
cmd_probe() {
  local mode="${1:-scan}" times="${2:-4,8,12,18,26,34,42,50}" scan kind pill t0 t wait i=0 out
  command -v "$ADB_BIN" >/dev/null 2>&1 || { echo "adb 없음"; return 1; }
  adb_ok || { echo "ADB 미연결"; return 1; }
  WM_OK=0; wm_size >/dev/null 2>&1 && WM_OK=1
  [ "$WM_OK" = "1" ] || { echo "화면 크기 확인 실패"; return 1; }
  ensure_screen >/dev/null 2>&1 || true
  case "$mode" in
    scan)
      scan=$(analyze_screen || true)
      printf '%s\n' "$scan"
      probe_upload scan
      fb_send "PROBE scan $(printf '%s' "$scan" | cut -c1-200)"
      ;;
    ad)
      ensure_tiktok >/dev/null 2>&1 || true
      scan=$(analyze_screen || true)
      kind=$(printf '%s\n' "$scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      if [ "$kind" != "REWARD_MAIN" ] && [ "$kind" != "REWARD_SCROLL" ]; then
        tap_rewards_tab; sleep 3
        close_popups
      fi
      rewards_scroll_top
      scan=$(analyze_screen || true)
      pill=$(ad_card_pill "$scan" || true)
      if [ -z "$pill" ]; then
        printf 'no_pill %s\n' "$scan"
        probe_upload nopill
        fb_send "PROBE no_pill"
        return 1
      fi
      printf 'tap pill y=%s | %s\n' "$pill" "$(printf '%s' "$scan" | cut -c1-200)"
      fb_send "PROBE_TAP y=$pill"
      tap $((W * 81 / 100)) "$pill"
      t0=$(now_s)
      for t in $(printf '%s' "$times" | tr ',' ' '); do
        case "$t" in ''|*[!0-9]*) continue ;; esac
        wait=$(( t - ( $(now_s) - t0 ) ))
        [ "$wait" -gt 0 ] && sleep "$wait"
        i=$((i + 1))
        out=$(analyze_screen || true)
        probe_upload "t$(printf '%02d' "$t")"
        printf 't=%ss %s\n' "$t" "$out"
        fb_send "PROBE t=${t}s $(printf '%s' "$out" | cut -c1-170)"
      done
      ;;
    *)
      echo "probe scan|ad"; return 1 ;;
  esac
  return 0
}

# 순수 Python 표준 라이브러리 전용 .raw 화면 분석기 (Termux에 PIL 없을 때)
_analyze_raw_py() {
  python3 - "$1" <<'PY' 2>/dev/null
import hashlib, struct, sys

with open(sys.argv[1], "rb") as f:
    hdr = f.read(12)
    if len(hdr) < 12:
        sys.exit(1)
    w, h, _ = struct.unpack("<III", hdr)
    if w < 200 or h < 400:
        sys.exit(1)

    def px(x, y):
        f.seek(12 + (y * w + x) * 4)
        b = f.read(4)
        return (b[0], b[1], b[2]) if len(b) >= 3 else (0, 0, 0)

    def is_orange(r, g, b):
        return (r > 215 and 50 <= g <= 135 and b < 55)

    def is_gray_pill(r, g, b):
        return (175 <= r <= 235 and 175 <= g <= 235 and 175 <= b <= 235 and max(r, g, b) - min(r, g, b) <= 18)

    def scan_col_runs(pred):
        bx1, bx2, bx3 = int(w * 0.78), int(w * 0.81), int(w * 0.85)
        runs, in_run, st = [], False, 0
        for y in range(int(h * 0.08), int(h * 0.90), 2):
            r1, g1, b1 = px(bx1, y)
            r2, g2, b2 = px(bx2, y)
            r3, g3, b3 = px(bx3, y)
            ok = pred(r2, g2, b2) and pred(r1, g1, b1) and pred(r3, g3, b3)
            if ok and not in_run:
                in_run = True; st = y
            elif not ok and in_run:
                in_run = False
                if y - st >= 14:
                    if runs and st - runs[-1][1] <= int(h * 0.025):
                        runs[-1] = (runs[-1][0], y)
                    else:
                        runs.append((st, y))
        return [(a + b) // 2 for a, b in runs if int(h * 0.012) <= (b - a) <= int(h * 0.075)]

    orange_btns = scan_col_runs(is_orange)
    gray_btns = scan_col_runs(is_gray_pill)

    mx = int(w * 0.22)
    ban_y, in_ban, bst = -1, False, 0
    for y in range(int(h * 0.35), int(h * 0.94), 3):
        r, g, b = px(mx, y)
        ok = (r < 90 and g > 155 and b > 190)
        if ok and not in_ban:
            in_ban = True; bst = y
        elif not ok and in_ban:
            in_ban = False
            if y - bst >= 30 and ban_y < 0:
                ban_y = bst; break
    if in_ban and int(h * 0.94) - bst >= 30 and ban_y < 0:
        ban_y = bst

    all_slots = sorted([(y, "O") for y in orange_btns] + [(y, "G") for y in gray_btns], key=lambda x: x[0])
    dedup_slots = []
    for y, stype in all_slots:
        if dedup_slots and abs(y - dedup_slots[-1][0]) < int(h * 0.04):
            if stype == "O":
                dedup_slots[-1] = (y, "O")
        else:
            dedup_slots.append((y, stype))

    edge_pts = []
    for y in (int(h * 0.06), int(h * 0.94)):
        for x in (int(w * 0.10), int(w * 0.50), int(w * 0.90)):
            r, g, b = px(x, y)
            edge_pts.append((r + g + b) // 3)
    center_pts = []
    for y in (int(h * 0.42), int(h * 0.52), int(h * 0.62)):
        for x in (int(w * 0.35), int(w * 0.50), int(w * 0.65)):
            r, g, b = px(x, y)
            center_pts.append((r + g + b) // 3)
    edge_avg = sum(edge_pts) // len(edge_pts)
    center_avg = sum(center_pts) // len(center_pts)

    # KCP 본인인증 팝업(출금 인증, 12-17 실측) — 흰 카드의 분홍 '계속'(49.8%,54.1%)과 아래 '나중에'(49.9%,59.9%).
    # 중심 샘플(52%)이 분홍 버튼에 걸려 min9<200 → MODALC=0 이 되므로 KIND 와 별개로 KCP=1 을 낸다.
    kcp = 0
    try:
        _pky = int(h * 541 / 1000)
        _pink = []
        for _pxr in (30, 50, 70):
            _r, _g, _b = px(int(w * _pxr / 100), _pky)
            _pink.append(_r > 200 and _g < 120 and _b < 150 and (_r - _g) >= 100)
        _r1, _g1, _b1 = px(int(w * 50 / 100), int(h * 47 / 100))
        _r2, _g2, _b2 = px(int(w * 50 / 100), int(h * 57 / 100))
        _wht = ((_r1 + _g1 + _b1) // 3 >= 200) and ((_r2 + _g2 + _b2) // 3 >= 200)
        if edge_avg < 115 and all(_pink) and _wht:
            kcp = 1
    except Exception:
        kcp = 0

    # 모달 판정: 9개 점 중 7개 이상 밝은 카드(>=200)이거나 작은 중앙 모달(y=0.38~0.56)이어야 하며, KCP 팝업은 제외한다.
    bright_cnt = sum(1 for v in center_pts if v >= 200)
    small_modal_pts = [sum(px(int(w * xf), int(h * yf))) / 3 for yf in (0.39, 0.45, 0.50, 0.54) for xf in (0.25, 0.50, 0.75)]
    small_below_lum = sum(px(int(w * 0.50), int(h * 0.58))) / 3
    small_bot_dim = sum(px(int(w * 0.50), int(h * 0.75))) / 3
    is_small_modal = (
        edge_avg < 105
        and kcp == 0
        and sum(1 for v in small_modal_pts if v >= 220) >= 9
        and (small_below_lum <= 120 or small_bot_dim <= 120)
    )
    modalc = 1 if ((bright_cnt >= 7 or is_small_modal) and kcp == 0) else 0
    # 하단 바텀시트 모달(상단 딤 + 하단 좌우 여백 흰색)도 POPUP_MODAL 로 분류한다.
    top_dim_pts = [sum(px(int(w * 0.50), int(h * yf))) / 3 for yf in (0.20, 0.25, 0.30, 0.35)]
    sheet_side_pts = [sum(px(int(w * xf), int(h * yf))) / 3 for yf in (0.60, 0.70, 0.80) for xf in (0.05, 0.95)]
    is_sheet_modal = (
        kcp == 0
        and all(60 <= v <= 165 for v in top_dim_pts)
        and sum(1 for v in sheet_side_pts if v >= 235) >= 4
    )
    is_modal = (edge_avg < 105 and center_avg > edge_avg + 65 and modalc == 1) or is_small_modal or is_sheet_modal

    kind = "AD_OR_SUB"
    if is_modal:
        kind = "POPUP_MODAL"
    elif ban_y > 0 and len([s for s in dedup_slots if s[0] < ban_y]) >= 2:
        kind = "REWARD_MAIN"
    elif len(dedup_slots) >= 1:
        kind = "REWARD_SCROLL"

    # 12x12 그리드 샘플 해시 (seek 기반 초고속)
    hs = bytearray()
    for gy in range(12):
        yy = int(h * (0.15 + 0.70 * gy / 11))
        for gx in range(12):
            xx = int(w * (0.15 + 0.70 * gx / 11))
            r, g, b = px(xx, yy)
            hs.append((r + g + b) // 3)
    fhash = hashlib.md5(bytes(hs)).hexdigest()[:12]

    best_x = None
    for x0, x1, pen in [(int(w * 0.82), int(w * 0.98), 0), (int(w * 0.02), int(w * 0.18), 1000)]:
        y0, y1 = int(h * 0.02), int(h * 0.15)
        vals = []
        pts_raw = []
        for y in range(y0, y1, 6):
            for x in range(x0, x1, 6):
                r, g, b = px(x, y)
                lv = (r + g + b) // 3
                vals.append(lv)
                pts_raw.append((x, y, lv))
        if not vals:
            continue
        svals = sorted(vals)
        med = svals[len(svals) // 2]
        pts = [(x, y) for x, y, lv in pts_raw if abs(lv - med) >= 42]
        if 4 <= len(pts) <= 180:
            cx = sum(p[0] for p in pts) // len(pts)
            cy = sum(p[1] for p in pts) // len(pts)
            score = len(pts) + pen
            if best_x is None or score < best_x[0]:
                best_x = (score, cx, cy)
    close_xy = f"{best_x[1]},{best_x[2]}" if best_x else "none"

    close_c = "none"
    if is_modal:
        cx0, cx1 = int(w * 0.44), int(w * 0.58)
        cy0, cy1 = int(h * 0.655), int(h * 0.755)
        step = max(2, int(w * 0.004))
        cpts = []
        for yy in range(cy0, cy1, step):
            if (sum(px(int(w * 0.35), yy)) // 3 > 140
                    and sum(px(int(w * 0.65), yy)) // 3 > 140):
                continue
            for xx in range(cx0, cx1, step):
                r, g, b = px(xx, yy)
                cpts.append((xx, yy, (r + g + b) // 3))
        if cpts:
            cavg = sum(p[2] for p in cpts) / len(cpts)
            cbright = [p for p in cpts if p[2] > cavg + 45]
            if cavg <= 90 and 6 <= len(cbright) <= 400:
                cmx = sum(p[0] for p in cbright) // len(cbright)
                cmy = sum(p[1] for p in cbright) // len(cbright)
                cnear = [p for p in cbright if abs(p[0] - cmx) < w * 0.02 and abs(p[1] - cmy) < h * 0.02]
                if len(cnear) >= 6:
                    cbx = [p[0] for p in cnear]
                    cby = [p[1] for p in cnear]
                    if (max(cbx) - min(cbx)) / w <= 0.045 and (max(cby) - min(cby)) / h <= 0.03:
                        def _lv(xx, yy):
                            r, g, b = px(max(0, min(w - 1, xx)), max(0, min(h - 1, yy)))
                            return (r + g + b) // 3
                        _nb = [_lv(cmx - int(w * 0.05), cmy), _lv(cmx + int(w * 0.05), cmy),
                               _lv(cmx, cmy - int(h * 0.04)), _lv(cmx, cmy + int(h * 0.04))]
                        if sum(1 for v in _nb if v < cavg + 20) >= 2:
                            close_c = f"{cmx},{cmy}"

    # 카드 경계(흰색 띠) — x 4.2% 는 카드 안쪽(255), 배경은 회색(242)
    cards = []
    in_c = False; cst = 0
    for y in range(int(h * 0.10), int(h * 0.90), 3):
        r, g, b = px(int(w * 0.042), y)
        wht = (r >= 250 and g >= 250 and b >= 250)
        if wht and not in_c:
            in_c = True; cst = y
        elif (not wht) and in_c:
            in_c = False
            if y - cst >= int(h * 0.03):
                cards.append((cst, y))
    cards_str = ",".join(f"{a}:{b}" for a, b in cards)

    # 카드 안의 연한 회색 박스(예: '내일 리워드 미리 예약하기' 의 지금 예약하고 내일 받으세요).
    # 글자 덤프가 막혀 있어 카드 내용을 글자로 못 읽으므로, 이 박스 + 주황 버튼 조합으로 예약 카드를 찾는다.
    gboxes = []
    for _a, _b in cards:
        rows = 0
        for yy in range(_a, _b, 3):
            hit = 0
            for xx in (int(w * 0.20), int(w * 0.35), int(w * 0.50), int(w * 0.65)):
                r, g, b = px(xx, yy)
                lv = (r + g + b) // 3
                if 243 <= lv <= 252:
                    hit += 1
            if hit >= 2:
                rows += 1
        if rows * 3 >= int(h * 0.025):
            gboxes.append((_a, _b))
    gbox_str = ",".join(f"{a}:{b}" for a, b in gboxes)

    # 그림 카드(잭팟 배너처럼 카드 안이 큰 이미지로 채워진 카드) — 하늘색 배너 판정이 그림에 따라
    # 흔들릴 때 '배너 위 카드'를 찾는 대체 기준으로 쓴다(12-13 실측: 39~40% vs 일반 카드 10% 이하).
    imgc = []
    for _a, _b in cards:
        _y0 = _a + (_b - _a) * 30 // 100
        _tot = 0; _col = 0
        for yy in range(_y0, _b, 16):
            for xx in range(int(w * 0.04), int(w * 0.96), 16):
                r, g, b = px(xx, yy)
                _tot += 1
                if (r + g + b) // 3 >= 50 and (max(r, g, b) - min(r, g, b)) >= 45:
                    _col += 1
        if _tot and _col * 100 // _tot >= 33 and (_b - _a) >= h * 12 // 100:
            imgc.append((_a, _b))
    imgc_str = ",".join(f"{a}:{b}" for a, b in imgc)

    # 내일 리워드 예약 페이지(깜짝 리워드 쇼룸) 판별용 실측 신호
    #   DOTCHK=1 → '포인트 예약' 단계가 이미 체크(흰 체크) = 오늘 예약 완료
    #   BTNBLK=1 → 화면 아래 가운데 검은 긴 버튼(지금 예약하기 / 알림 받기)
    _r, _g, _b = px(int(w * 0.219), int(h * 0.727))
    dotchk = 1 if ((_r + _g + _b) // 3) >= 200 else 0
    bdark = 0; btot = 0
    for yy in range(int(h * 0.845), int(h * 0.875), 4):
        for xx in range(int(w * 0.30), int(w * 0.70), 8):
            r, g, b = px(xx, yy)
            btot += 1
            if (r + g + b) // 3 < 60:
                bdark += 1
    btnblk = 1 if (btot and bdark * 100 // btot >= 50) else 0

    # 광고 화면(리워드 영상 광고) 판정 — 상태표시줄 바로 아래 오른쪽 띠가 검정이고 그 안에 흰 × 글리프.
    # 12-13 실측: 광고 × 는 1440x3120 에서 (1338,228) = 92.9%,7.3%. 예전 CLOSE 탐색은
    # y 2~15% 를 훑어 상태표시줄 아이콘(밝은 글리프)을 × 로 잡았고, 그래서 광고가 안 닫혔다.
    adx = "none"; adbar = 0
    abx0, abx1 = int(w * 0.86), int(w * 0.995)
    aby0, aby1 = int(h * 0.045), int(h * 0.108)
    apts = []; adark = 0; atot = 0
    for yy in range(aby0, aby1, 3):
        for xx in range(abx0, abx1, 3):
            r, g, b = px(xx, yy)
            lv = (r + g + b) // 3
            atot += 1
            if lv < 60:
                adark += 1
            elif lv >= 120:
                apts.append((xx, yy))
    if atot and adark >= atot * 55 // 100:
        adbar = 1
        if 6 <= len(apts) <= 900:
            axs = [p[0] for p in apts]; ays = [p[1] for p in apts]
            if (max(axs) - min(axs)) <= w * 0.09 and (max(ays) - min(ays)) <= h * 0.05:
                adx = f"{sum(axs) // len(axs)},{sum(ays) // len(ays)}"

    slots_str = ",".join(f"{y}:{t}" for y, t in dedup_slots)
    btns_str = ",".join(str(y) for y in orange_btns)
    grays_str = ",".join(str(y) for y in gray_btns)
    print(f"KIND={kind} W={w} H={h} BANNER={ban_y} SLOTS={slots_str or 'none'} BTNS={btns_str} GRAYS={grays_str or 'none'} CARDS={cards_str or 'none'} GBOX={gbox_str or 'none'} IMGC={imgc_str or 'none'} HASH={fhash} CLOSE={close_xy} CLOSE_C={close_c} ADX={adx} ADBAR={adbar} MODALC={modalc} DOTCHK={dotchk} BTNBLK={btnblk} KCP={kcp}")
PY
}

analyze_screen() {
  user_using_other_app && { echo "ERR=user_app"; return 2; }
  local png_local="$STATE_DIR/tk_sc.png" raw_local="$STATE_DIR/tk_sc.raw"
  mkdir -p "$STATE_DIR" 2>/dev/null
  if python3 -c "import PIL" 2>/dev/null; then
    rm -f "$png_local" 2>/dev/null
    ash "screencap -p /data/local/tmp/tk_sc.png" >/dev/null 2>&1 || { echo "ERR=screencap"; return 1; }
    A pull /data/local/tmp/tk_sc.png "$png_local" >/dev/null 2>&1 || { echo "ERR=pull"; return 1; }
    [ -s "$png_local" ] || { echo "ERR=empty"; return 1; }
    _analyze_png_py "$png_local"
    return $?
  fi
  rm -f "$raw_local" 2>/dev/null
  ash "screencap /data/local/tmp/tk_sc.raw" >/dev/null 2>&1 || { echo "ERR=screencap"; return 1; }
  A pull /data/local/tmp/tk_sc.raw "$raw_local" >/dev/null 2>&1 || { echo "ERR=pull"; return 1; }
  [ -s "$raw_local" ] || { echo "ERR=empty"; return 1; }
  _analyze_raw_py "$raw_local"
}

screencap_scan_rewards() {
  analyze_screen
}

find_ad_close_xy() {
  local res xy
  res=$(analyze_screen || true)
  xy=$(printf '%s\n' "$res" | sed -n 's/.*CLOSE=\([0-9]*,[0-9]*\).*/\1/p')
  [ -n "$xy" ] && { printf '%s %s\n' "${xy%,*}" "${xy#*,}"; return 0; }
  return 1
}

# 모달 하단 중앙 × 좌표(픽셀). 없으면 빈값
find_ad_close_center() {
  local res xy
  res=$(analyze_screen || true)
  xy=$(printf '%s\n' "$res" | sed -n 's/.*CLOSE_C=\([0-9]*,[0-9]*\).*/\1/p')
  [ -n "$xy" ] && { printf '%s %s\n' "${xy%,*}" "${xy#*,}"; return 0; }
  return 1
}

# 검색 화면인가? (60회 검색 카드를 광고로 오탭했을 때의 대표 증상)
is_search_screen() {
  local a
  a=$(fg_act)
  case "$a" in
    *SearchResultActivity*|*SearchActivity*|*search.pages*|*Search*) return 0 ;;
  esac
  if [ "${UI_OK:-0}" = "1" ] && ui_has_any "회원님이 좋아할 만한 콘텐츠" "최근 검색어" "인기 검색어" "검색 필드 지우기"; then
    return 0
  fi
  return 1
}

# 댓글 바텀시트/입력 화면인가? (하단 y=92%가 댓글 입력칸이라 폴백 탭 시 ime_open 루프 발생)
is_comment_screen() {
  [ "${UI_OK:-0}" = "1" ] || return 1
  ui_has_any "댓글 추가" "댓글 입력" "댓글을 입력" "개의 댓글" "댓글 보기"
}

# 오탭한 광고 후보는 같은 사이클에서만 건너뛴다
# (y값은 스크롤에 따라 같은 값이 정답 광고 카드일 때도 있어서 저장하지 않는다)

# 확실한 REWARD_MAIN 화면 복구 상태 머신
ensure_reward_main() {
  local try=0 res kind
  while [ "$try" -lt 3 ]; do
    user_using_other_app && return 2
    close_popups
    ui_refresh_opt || true
    res=$(analyze_screen || true)
    kind=$(printf '%s\n' "$res" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
    # 0101a: REWARD_SCROLL(스크롤된 리워드 페이지·스켈레톤)도 리워드 화면으로 본다
    case "$kind" in REWARD_MAIN|REWARD_SCROLL) printf '%s\n' "$res"; return 0 ;; esac
    if [ "$(scan_kcp "$res")" = "1" ]; then
      # KCP 본인인증 팝업(교환 센터) — '나중에'로 닫고, 교환 센터면 back 후 리워드로
      dismiss_kcp_modal || true
      recover_from_withdraw || true
      res=$(analyze_screen || true)
      kind=$(printf '%s\n' "$res" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      case "$kind" in REWARD_MAIN|REWARD_SCROLL) printf '%s\n' "$res"; return 0 ;; esac
    elif [ "$kind" = "POPUP_MODAL" ]; then
      tap $((W * 50 / 100)) $((H * 72 / 100)); sleep 1
      back; sleep 1
    elif [ "$try" -eq 0 ]; then
      tap_rewards_tab; sleep 3
    elif [ "$try" -eq 1 ]; then
      back; sleep 1.5
      [ "$(fg_pkg)" = "$PKG" ] || ensure_tiktok || true
      tap_rewards_tab; sleep 3
    else
      A shell am force-stop "$PKG" >/dev/null 2>&1 || true
      sleep 2
      launch_tiktok; sleep 4
      tap_rewards_tab; sleep 4
    fi
    try=$((try + 1))
  done
  analyze_screen || true
}

# 페이지 맨 위로 올린다 (위로 미는 손가락 동작 여러 번)
rewards_scroll_top() {
  local i=0 j=0 h0 h1
  # 12-16 실측: 이 리워드 페이지는 왼쪽 여백(4%W) 스와이프를 **전혀** 먹지 않았다(화면이 그대로).
  # 화면 가운데를 길고 늦게(1000ms) 밀어야 스크롤됐고, 그래서 옛 경로는 맨 위로 못 돌아가
  # 계속 아래 위치에서 AD_NO_CARD 만 반복했다. 가운데 → (안 변하면) 여백 순으로 시도한다.
  h0=$(analyze_screen 2>/dev/null | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
  while [ "$i" -lt 3 ]; do
    user_using_other_app && return 2
    i=$((i+1))
    swipe $((W * 50 / 100)) $((H * 72 / 100)) $((W * 50 / 100)) $((H * 30 / 100)) 1000 || return 2
    sleep 0.8
  done
  h1=$(analyze_screen 2>/dev/null | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
  if [ -n "$h0" ] && [ "$h0" = "$h1" ]; then
    while [ "$j" -lt 3 ]; do
      user_using_other_app && return 2
      j=$((j+1))
      swipe $((W * 4 / 100)) $((H * 25 / 100)) $((W * 4 / 100)) $((H * 80 / 100)) 800 || return 2
      sleep 0.7
    done
  fi
}

# 리워드 페이지는 uiautomator 가 idle 을 안 줘서(ERROR: could not get idle state)
# 글자 덤프가 막힌다. 그래서 맨 위 고정 레이아웃에서 '추천 리워드' 카드들의 주황 버튼을 픽셀로 눌러 받는다.
PIXEL_SWEEP_TS=0
pixel_reward_sweep() {
  local res btns y i=0 n=0 lo hi k
  [ "${PIXEL_SWEEP:-1}" = "1" ] || return 0
  [ $(( $(now_s) - ${PIXEL_SWEEP_TS:-0} )) -lt 600 ] && return 0
  PIXEL_SWEEP_TS=$(now_s)
  rewards_scroll_top
  # 12-17 실측: 보상 페이지 맨 위에서 60~63% 주황 버튼(≈y 1930)은 '출금/교환' 진입이라 누르면
  # 교환 센터 → KCP 본인인증 팝업이 뜬다. 하한을 66% 로 올려 상단 출금 영역을 제외한다.
  lo=$((H * 66 / 100)); hi=$((H * 86 / 100))
  while [ "$i" -lt 3 ]; do
    i=$((i+1))
    res=$(analyze_screen || true)
    if kcp_guard "$res"; then res="$KCP_LAST_SCAN"; fi
    k=$(scan_kind "$res")
    case "$k" in REWARD_MAIN|REWARD_SCROLL) ;; *) break ;; esac
    btns=$(printf '%s\n' "$res" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p')
    [ -n "$btns" ] || break
    y=$(printf '%s' "$btns" | tr ',' '\n' | awk -v lo="$lo" -v hi="$hi" '$1+0>=lo && $1+0<=hi { print; exit }')
    [ -n "$y" ] || break
    tap $((W * 81 / 100)) "$y"
    n=$((n+1))
    sleep 2.2
    res=$(analyze_screen || true)
    if kcp_guard "$res"; then res="$KCP_LAST_SCAN"; fi
    case "$(scan_kind "$res")" in REWARD_MAIN|REWARD_SCROLL) ;; *) recover_from_withdraw >/dev/null 2>&1 || true ;; esac
    close_popups
    ui_refresh 2>/dev/null && { on_rewards || { back; sleep 1.2; }; }
    log INFO "픽셀 리워드 탭 y=$y (${n}번째)"
    fb_send "PIXEL_REWARD_TAP y=$y n=$n"
  done
  if [ "$n" -gt 0 ]; then
    REWARDS=$((REWARDS + n))
    LAST_BLIND_REW_TS=$(now_s)
    fb_send "PIXEL_REWARD_SWEEP n=$n"
  fi
  return 0
}

# 배너(잭팟 카드 그림) 바로 위에서 끝나는 마지막 카드 = 매일 광고 시청하기 카드.
# 카드 경계로 찾으므로 카드 순서·슬롯 개수가 바뀌어도 안 흔들린다.
ad_card_pill() { # ad_card_pill "<scan>" → 그 카드의 주황 버튼 y
  local scan="$1" cards ban c a b prev="" pill
  cards=$(printf '%s\n' "$scan" | sed -n 's/.*CARDS=\([^ ]*\).*/\1/p')
  ban=$(printf '%s\n' "$scan" | sed -n 's/.*BANNER=\([-0-9]*\).*/\1/p')
  case "$ban" in ''|*[!0-9]*) return 1 ;; esac
  [ "$ban" -gt 0 ] || return 1
  [ -n "$cards" ] && [ "$cards" != "none" ] || return 1
  for c in $(printf '%s' "$cards" | tr ',' ' '); do
    a=${c%:*}; b=${c#*:}
    case "$a$b" in ''|*[!0-9]*) continue ;; esac
    [ "$b" -lt "$ban" ] || break
    prev="$c"
  done
  [ -n "$prev" ] || return 1
  pill=$(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p' | tr ',' '\n' | awk -v lo="$(( ${prev%:*} + 20 ))" -v hi="${prev#*:}" '$1+0>=lo && $1+0<=hi { print; exit }')
  [ -n "$pill" ] && { printf '%s\n' "$pill"; return 0; }
  return 1
}

# 화면에 '매일 광고' 카드가 있으면 그 카드의 시작/시청 버튼을 글자로 누른다 (오탭 방지)
ad_tap_button_text() {
  local line ty ymin ymax btn
  [ -n "$UI_TABLE" ] && [ -n "$AWK" ] || return 1
  line=$(ui_match "매일 광고" sub 0 100 | head -1)
  [ -n "$line" ] || return 1
  ty=$(printf '%s' "$line" | cut -f3)
  ymin=$(( ty * 100 / H - 2 )); [ "$ymin" -lt 0 ] && ymin=0
  ymax=$(( ty * 100 / H + 22 )); [ "$ymax" -gt 100 ] && ymax=100
  btn=$(ui_match "시작" exact "$ymin" "$ymax" | head -1)
  [ -z "$btn" ] && btn=$(ui_match "시청" exact "$ymin" "$ymax" | head -1)
  [ -n "$btn" ] || return 1
  tap_line "$btn"
  return 0
}

# 화면 스캔에서 배너 기준 y 를 뽑는다. 하늘색 배너(BANNER)가 없으면 '그림 카드' 상단을 대신 쓴다.
# (잭팟 그림이 바뀌면 하늘색 판정이 0 이 되어 AD_STALE_SCAN/AD_BLIND_NO_SLOT 이 나던 문제)
scan_ban() { # scan_ban "<scan>" → 배너/그림카드 상단 y (없으면 -1)
  local scan="$1" b ib
  b=$(printf '%s\n' "$scan" | sed -n 's/.*BANNER=\([-0-9]*\).*/\1/p')
  case "$b" in ''|*[!0-9-]*) b=-1 ;; esac
  if [ "$b" -le 0 ] 2>/dev/null; then
    ib=$(printf '%s\n' "$scan" | sed -n 's/.*IMGC=\([^ ]*\).*/\1/p')
    case "$ib" in
      ''|none) : ;;
      *)
        b=$(printf '%s' "$ib" | tr ',' '\n' | awk -F: -v lo="$((H * 28 / 100))" '$1+0 >= lo { print $1; exit }')
        case "$b" in ''|*[!0-9]*) b=-1 ;; esac
        ;;
    esac
  fi
  printf '%s' "$b"
}

# '카드(흰 띠)가 있는 리워드 페이지'인가 — 슬롯만 있고 카드가 없는 화면은 시스템 알림창·퀵세팅이다(12-16 실측).
# 알림창은 달·볼륨·게임정리 같은 회색 타원이 폭 78~85% 열에 있어 SLOTS 는 잡히지만 CARDS 는 none 이다.
scan_is_reward_page() { # scan_is_reward_page "<scan>"
  local scan="$1" slots cards ban
  slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
  case "$slots" in ''|none) return 1 ;; esac
  ban=$(scan_ban "$scan")
  [ "${ban:-0}" -gt 0 ] 2>/dev/null && return 0
  cards=$(printf '%s\n' "$scan" | sed -n 's/.*CARDS=\([^ ]*\).*/\1/p')
  case "$cards" in ''|none) return 1 ;; esac
  return 0
}

# 화면 종류: KIND 가 REWARD_SCROLL 이어도 배너(또는 그림 카드)가 잡히면 리워드 메인으로 본다
scan_kind() { # scan_kind "<scan>"
  local scan="$1" k b
  k=$(printf '%s\n' "$scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
  case "$k" in ''|ERR*) printf '%s' "$k"; return 0 ;; esac
  if [ "$k" = "REWARD_SCROLL" ]; then
    b=$(scan_ban "$scan")
    [ "${b:-0}" -gt 0 ] 2>/dev/null && k="REWARD_MAIN"
  fi
  printf '%s' "$k"
}

# KCP 본인인증 팝업(교환 센터 출금 인증) 판독 — 흰 카드의 분홍 '계속'(49.8%,54.1%) + 아래 회색 '나중에'(49.9%,59.9%)
scan_kcp() { # scan_kcp "<scan>" → 1/0
  local v
  v=$(printf '%s\n' "$1" | sed -n 's/.*KCP=\([01]\).*/\1/p')
  printf '%s' "${v:-0}"
}

# ── 0101a: 블라인드(BLIND_SCAN_FAIL) 복구 판정 ────────────────────────────────
# 01-01 실측: 리워드 카드가 사라진 뒤 20스텝 블라인드 스캔이 피드까지 넘어갔고,
#   피드 상단의 검색 돋보기(1342,224)를 광고 ×(ADX)로, 어두운 상단 바를 ADBAR=1 로 읽어
#   BLIND_AD_CLOSE 가 검색 화면을 열었다. 그 뒤 back 두 번으로 앱이 홈까지 나가
#   PT_TAB_RELAUNCH 가 반복됐다(6시간 21분 정체, BLIND_AD_CLOSE 117회·PT_TAB_RELAUNCH 479회).
act_is_main_like() { # 틱톡 메인(피드·리워드 탭) 액티비티인가 — 여기서 back 을 누르면 앱이 홈으로 나간다
  case "$1" in *MainActivity*|*SplashActivity*) return 0 ;; esac
  return 1
}

blind_is_feed_scan() { # blind_is_feed_scan "<scan>" "<act>" → 0=피드(검색 아이콘을 광고 ×로 오인한 스캔)
  local scan="$1" act="$2" kind adx adbar slots ax ay
  kind=$(printf '%s\n' "$scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
  [ "$kind" = "AD_OR_SUB" ] || return 1
  act_is_main_like "$act" || return 1
  slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
  case "$slots" in ''|none) ;; *) return 1 ;; esac
  adbar=$(printf '%s\n' "$scan" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
  [ "$adbar" = "1" ] || return 1
  adx=$(printf '%s\n' "$scan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
  [ -n "$adx" ] || return 0
  # 우상단 검색 돋보기 실측(1342,224) 부근이면 여전히 피드 상단으로 본다
  ax=${adx%,*}; ay=${adx#*,}
  [ "$ax" -ge 1280 ] 2>/dev/null && [ "$ax" -le 1410 ] && [ "$ay" -ge 170 ] && [ "$ay" -le 300 ]
}

blind_scan_action() { # blind_scan_action "<scan>" "<act>" "<search 0/1>" → search|feed|adclose|modal|adx|back|none
  local scan="$1" act="$2" srch="${3:-0}" kind adx adbar
  [ "$srch" = "1" ] && { printf 'search'; return 0; }
  kind=$(printf '%s\n' "$scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
  adx=$(printf '%s\n' "$scan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
  adbar=$(printf '%s\n' "$scan" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
  case "$kind" in
    REWARD_MAIN|REWARD_SCROLL) printf 'none'; return 0 ;;
    POPUP_MODAL) printf 'modal'; return 0 ;;
  esac
  if [ "$kind" = "AD_OR_SUB" ]; then
    if blind_is_feed_scan "$scan" "$act"; then printf 'feed'; return 0; fi
    if is_ad_activity "$act"; then printf 'adclose'; return 0; fi
    if [ -n "$adx" ] || [ "$adbar" = "1" ]; then printf 'adx'; return 0; fi
  fi
  if act_is_main_like "$act"; then printf 'feed'; return 0; fi
  printf 'back'
}

# BLIND_SCAN_FAIL 연속 횟수(파일에 누적). 한도(기본 3)에 닿으면 1 반환 = 쿨다운 탈출, BLIND_BSF_N 에 횟수
blind_bsf_bump() {
  local n
  n=$(cat "$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || echo 0)
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n + 1))
  BLIND_BSF_N="$n"
  if [ "$n" -ge "${BLIND_BSF_MAX:-3}" ]; then
    printf '0' >"$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || true
    return 1
  fi
  printf '%s' "$n" >"$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || true
  return 0
}
blind_bsf_reset() { printf '0' >"$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || true; }

# KCP 본인인증 팝업 닫기 — 분홍 '계속'은 절대 누르지 않는다.
#   12-17 실측(1440x3120 환산): 카드 x 228..1141, y 1137..1982 / '계속' 중심 (718,1689)=54.1% / '나중에' 중심 (718,1870)=59.9%
#   UI 덤프가 되면 글자 '나중에' exact, 블라인드면 (50%, 59.9%) 좌표.
dismiss_kcp_modal() { # 0=닫힘(또는 없음), 1=안 닫힘
  local i=0 sc
  while [ "$i" -lt 2 ]; do
    i=$((i + 1))
    if [ "${UI_OK:-0}" = "1" ] && ui_refresh && tap_text "나중에" exact; then
      dbg "kcp_later=text"
    else
      tap $((W * 50 / 100)) $((H * 599 / 1000))
      dbg "kcp_later=coord"
    fi
    fb_send "KCP_LATER try=$i"
    sleep 1.4
    sc=$(analyze_screen || true)
    [ "$(scan_kcp "$sc")" = "1" ] || { log INFO "KCP 본인인증 팝업 → 나중에 탭으로 닫음 (${i}번째)"; return 0; }
  done
  log WARN "KCP 본인인증 팝업이 '나중에' 탭으로 닫히지 않음"
  return 1
}

# 교환 센터(KCP 팝업이 떠 있던 서브 화면)에서 리워드 페이지로 복귀한다.
#   KCP 팝업이 남아 있으면 먼저 '나중에' → back 1회 → (안 되면) 좌상단 ＜ → 포인트 탭
recover_from_withdraw() {
  local i=0 sc k
  while [ "$i" -lt 2 ]; do
    i=$((i + 1))
    sc=$(analyze_screen || true)
    if [ "$(scan_kcp "$sc")" = "1" ]; then dismiss_kcp_modal || true; sc=$(analyze_screen || true); fi
    k=$(scan_kind "$sc")
    case "$k" in REWARD_MAIN|REWARD_SCROLL) return 0 ;; esac
    back; sleep 1.4
    sc=$(analyze_screen || true)
    if [ "$(scan_kcp "$sc")" = "1" ]; then dismiss_kcp_modal || true; sc=$(analyze_screen || true); fi
    k=$(scan_kind "$sc")
    case "$k" in REWARD_MAIN|REWARD_SCROLL) return 0 ;; esac
    if [ "${UI_OK:-0}" = "1" ] && ui_refresh; then
      on_rewards && return 0
      if [ "$(wrong_screen_kind)" = "withdraw" ]; then
        tap $((W * 70 / 1000)) $((H * 63 / 1000)); sleep 1.2   # 좌상단 ＜
        sc=$(analyze_screen || true)
        k=$(scan_kind "$sc")
        case "$k" in REWARD_MAIN|REWARD_SCROLL) return 0 ;; esac
      fi
    fi
  done
  tap_rewards_tab >/dev/null 2>&1 || true
  sleep 3
  sc=$(analyze_screen || true)
  k=$(scan_kind "$sc")
  case "$k" in REWARD_MAIN|REWARD_SCROLL) return 0 ;; esac
  return 1
}

# 스캔에 KCP 팝업이 있으면 '나중에'로 닫고 교환 센터면 리워드로 복귀. 새 스캔은 KCP_LAST_SCAN 에.
# 반환 0=KCP 였음, 1=아니었음.
KCP_LAST_SCAN=""
kcp_guard() { # kcp_guard "<scan>"
  local sc="$1"
  [ "$(scan_kcp "$sc")" = "1" ] || return 1
  log WARN "KCP 본인인증 팝업 감지 → 나중에로 닫고 리워드 복귀"
  fb_send "KCP_MODAL_DETECT"
  dismiss_kcp_modal || true
  recover_from_withdraw || true
  KCP_LAST_SCAN=$(analyze_screen || true)
  return 0
}

# ── 글자 덤프 없는 미션 (12-13 실측 경로) ─────────────────────────────────────
# 내일 리워드 미리 예약: 리워드 페이지에서 '연한 회색 박스(GBOX)'가 있는 카드의 주황 버튼을 누르고,
# 예약 페이지(검은 긴 버튼)에서 DOTCHK 로 이미 예약됐는지 확인한 뒤에만 실행한다.
# 실측: 예약 카드 = 박스 y 592~628 / 버튼 (388,532)@480x1040 → 예약 페이지 = 아래 (240,887) '지금 예약하기'.
reserve_blind_flow() { # 0=처리(했거나 이미 됨), 그 외=대상 없음
  # 12-13 실측: 회색 박스 카드가 '14일 연속 출석(알림주기)' 과 '내일 리워드 예약' 둘 다라서
  # 첫 후보가 알림주기(=푸시 구독)로 열릴 수 있다. 검증(DOTCHK)도 예약 페이지에서 1/0 이 갈려
  # 자동 실행은 기본 꺼둔다. 글자 덤프가 되는 환경에서만 rewards_text_pass 경로로 처리한다.
  [ "${RESERVE_BLIND:-0}" = "1" ] || return 0
  [ "${DAILY_RESERVE:-1}" = "1" ] || return 0
  load_daily
  [ "${RESERVE_DONE:-0}" = "1" ] && return 0
  local scan gb btns c a b pill i=0 done_ok=0
  while [ "$i" -lt 3 ]; do
    i=$((i+1))
    scan=$(analyze_screen || true)
    case "$scan" in *KIND=REWARD*) : ;; *) return 0 ;; esac
    gb=$(printf '%s\n' "$scan" | sed -n 's/.*GBOX=\([^ ]*\).*/\1/p')
    [ -n "$gb" ] && [ "$gb" != "none" ] && break
    gb=""
    scroll_content_down; sleep 1.2
  done
  if [ -z "$gb" ]; then
    log INFO "예약 카드(회색 박스) 못 찾음 — 건너뜀"
    return 0
  fi
  btns=$(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p')
  for c in $(printf '%s' "$gb" | tr ',' ' '); do
    a=${c%:*}; b=${c#*:}
    pill=$(printf '%s' "$btns" | tr ',' '\n' | awk -v lo="$a" -v hi="$b" '$1+0>lo && $1+0<hi { print; exit }')
    [ -n "$pill" ] || continue
    tap $((W * 81 / 100)) "$pill"
    sleep 2.5
    scan=$(analyze_screen || true)
    case "$scan" in *KIND=REWARD*) log INFO "예약 후보 y=$pill → 변화 없음"; continue ;; esac
    # 예약 페이지: 아래 가운데 검은 긴 버튼이 있으면 이 화면이 맞다
    local dc bb
    dc=$(printf '%s\n' "$scan" | sed -n 's/.*DOTCHK=\([01]\).*/\1/p')
    bb=$(printf '%s\n' "$scan" | sed -n 's/.*BTNBLK=\([01]\).*/\1/p')
    # 이미 예약된 화면(포인트 예약 단계 흰 체크)이면 아무것도 누르지 않고 되돌아온다
    if [ "$dc" = "1" ]; then
      RESERVE_DONE=1; save_daily
      log INFO "내일 리워드 이미 예약됨 (y=$pill)"
      fb_send "RESERVE_ALREADY y=$pill"
      back; sleep 1.5
      return 0
    fi
    if [ "$bb" != "1" ]; then
      log INFO "예약 페이지 아님 (y=$pill, btnblk=$bb) — 되돌림"
      back; sleep 1.2; back; sleep 1.5
      continue
    fi
    tap $((W * 50 / 100)) $((H * 853 / 1000)); sleep 3
    scan=$(analyze_screen || true)
    dc=$(printf '%s\n' "$scan" | sed -n 's/.*DOTCHK=\([01]\).*/\1/p')
    if [ "$dc" = "1" ]; then
      RESERVE_DONE=1; save_daily; done_ok=1
      log INFO "내일 리워드 예약 완료 (y=$pill)"
      fb_send "RESERVE_OK y=$pill"
    else
      log WARN "예약 확인 안 됨 (dotchk=$dc) — 되돌림"
      fb_send "RESERVE_UNKNOWN y=$pill dotchk=$dc"
    fi
    back; sleep 1.5
    [ "$done_ok" = "1" ] && return 0
  done
  return 0
}

# 검색 6회: 카드 글자를 못 읽으므로 피드 오른쪽 위 돋보기로 직접 검색한다(실측 92.9%,7.2% → 검색 93.3%,7.0%).
# _실측: 이 경로로 검색하면 앱의 '2/6번 검색' 카운터가 실제로 올라간다(12-13 07:00 확인)._
search6_blind_flow() { # 0=처리
  [ "${SEARCH_MISSION:-1}" = "1" ] || return 0
  load_daily
  local n=${SEARCH_DONE:-0} i=0 fg
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  [ "$n" -lt 6 ] || return 0
  [ -f "$STOP_FILE" ] && return 0
  ensure_tiktok || return 0
  back_to_feed
  sleep 1
  # 피드·검색 화면은 uiautomator 덤프가 된다(리워드 페이지만 안 됨 — 12-13 실측).
  # 댓글 입력창이 열려 있으면 input text 가 댓글로 들어갈 수 있으므로 그때는 건너뛴다.
  if ui_refresh; then
    if ui_has "말 한마디" sub; then
      back; sleep 1
      ui_refresh || true
    fi
    if ui_has "말 한마디" sub; then
      log WARN "댓글 입력창이 열려 있어 검색 미션 건너뜀"
      fb_send "SEARCH6_SKIP comment_sheet"
      return 0
    fi
  fi
  while [ "$i" -lt 6 ] && [ "$n" -lt 6 ]; do
    i=$((i+1))
    [ -f "$STOP_FILE" ] && return 0
    local fgact
    fgact=$(fg_act)
    case "$fgact" in
      *Search*) back; sleep 1.2; back; sleep 1.2 ;;
    esac
    tap $((W * 929 / 1000)) $((H * 72 / 1000)); sleep 3
    fgact=$(fg_act)
    case "$fgact" in
      *Search*) : ;;
      *) log WARN "검색 화면 아님($fgact) — 검색 미션 중단"; back; sleep 1; return 0 ;;
    esac
    # 입력 전 한 번 더 확인: 댓글 입력창("말 한마디")이 보이면 절대 입력하지 않는다
    if ui_refresh; then
      if ui_has "말 한마디" sub; then
        log WARN "댓글 입력창 감지 — 입력하지 않고 검색 미션 중단"
        fb_send "SEARCH6_SKIP comment_sheet2"
        back; sleep 1; return 0
      fi
    fi
    ash "input text \"$SEARCH_WORD\"" >/dev/null 2>&1
    sleep 1
    tap $((W * 933 / 1000)) $((H * 70 / 1000)); sleep 4
    n=$((n+1)); SEARCH_DONE="$n"; save_daily
    log INFO "검색 $n/6 ($SEARCH_WORD)"
    fb_send "SEARCH_BLIND n=$n/6"
    back; sleep 1.2; back; sleep 1.5
    fg=$(fg_pkg)
    [ "$fg" = "$PKG" ] || ensure_tiktok || return 0
  done
  [ "$n" -ge 6 ] && { log INFO "오늘 검색 6회 완료"; fb_send "SEARCH6_DONE 6/6"; }
  return 0
}

# 광고 카드 버튼 후보 y 목록. 배너가 보이면 배너 위 마지막 카드 버튼(매일 광고)이 1순위.
# 잭팟 그림이 바뀌면 배너(하늘색) 판정이 흔들려 후보가 비는 일이 있어, 나머지 주황 버튼도
# 후보로 올린다(탭 후 광고 화면인지 검증하고 아니면 되돌아온다).
# 배너 위 카드의 주황 버튼 y. 하늘색 배너가 없으면 그림 카드 기준으로 보정한 스캔을 쓴다.
ad_pill() { # ad_pill "<scan>"
  local scan="$1" _ban
  _ban=$(scan_ban "$scan")
  if [ "${_ban:-0}" -gt 0 ] 2>/dev/null; then
    case "$scan" in *BANNER=*) scan=$(printf '%s' "$scan" | sed "s/BANNER=[-0-9]*/BANNER=$_ban/") ;; esac
  fi
  ad_card_pill "$scan"
}

ad_candidates() { # ad_candidates "<scan>" [max]
  local scan="$1" max="${2:-3}" pill out="" deferred="" b n _cy _im _tol _cards _ban _cdy _bdy _wbd _cdys
  # 12-16 실측: 광고 카드는 화면 아래(80~90%)에 걸릴 때가 많다. 옛 상한 82% 는 그 버튼을 후보에서 지웠다.
  local hi=$((H * 93 / 100))
  # 12-17 실측: 맨 위 레이아웃의 60~65%(≈y 1930) 주황 버튼은 '출금/교환' 진입이다 — 누르면 교환 센터→KCP 팝업(자주 뜸).
  # 이 대역을 후보에서 빼지게 해 상단 출금 영역 오탭을 막는다.
  local wlo=$((H * 60 / 100)) whi=$((H * 65 / 100))
  # 큰 그림 카드(잭팟·캔디병·원판 등 이벤트)는 광고가 아니다. 누르면 웹뷰 이벤트가 열려 닫는 데 수분이 걸린다.
  _im=$(printf '%s\n' "$scan" | sed -n 's/.*IMGC=\([^ ]*\).*/\1/p')
  _cards=$(printf '%s\n' "$scan" | sed -n 's/.*CARDS=\([^ ]*\).*/\1/p')
  _ban=$(scan_ban "$scan")
  _tol=$((H * 30 / 1000))
  # 이번 스캔의 스크롤 구역에서 '검색 오탭'으로 기억된 dy (1227a) — 진짜 광고 dy 는 막지 않는다
  _wbd=$(wrong_slot_blocked_dys "$scan" "$_ban" 2>/dev/null || true)
  # 1229b: bad_card_dy 도 같은 스크롤 구역 서명과 함께 대조한다(다른 레이아웃 오차단 제거)
  _cdys=$(ad_layout_dys "$scan" "$_ban" 2>/dev/null || true)
  # 지난 사이클에서 '진짜 광고'로 확정된 y 를 1순위로 (있으면).
  # 12-27 1227a: 확정 당시의 배너 상대오프셋(ad_card_dy)도 같아야 한다 — 절대 y 만 보면
  # 스크롤 위치가 바뀐 뒤 그 y 의 다른 카드(08:08 실측 y=1638 SplashActivity)를 먼저 눌렀다.
  _cy=$(cat "$STATE_DIR/ad_card_y" 2>/dev/null || true)
  case "$_cy" in ''|*[!0-9]*) _cy="" ;; esac
  _cdy=$(cat "$STATE_DIR/ad_card_dy" 2>/dev/null || true)
  case "$_cdy" in ''|*[!0-9]*) _cdy="" ;; esac
  if [ -n "$_cy" ]; then
    b=$(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p' | tr ',' '\n' | awk -v c="$_cy" -v tol="$_tol" '$1+0>=c-tol && $1+0<=c+tol { print; exit }')
    if [ -n "$b" ] && [ -n "$_cdy" ] && [ "${_ban:-0}" -gt 0 ] 2>/dev/null; then
      _bdy=$(( _ban - b ))
      [ "$_bdy" -ge $(( _cdy - 24 )) ] && [ "$_bdy" -le $(( _cdy + 24 )) ] || b=""
    fi
    [ -n "$b" ] && ! bad_card_dy_is "$b" "$_ban" "$_cdys" && ! wrong_dy_blocked "$b" "$_ban" "$_wbd" && out="$b"
  fi
  pill=$(ad_pill "$scan" || true)
  if [ -n "$pill" ]; then
    if ! bad_card_is "$pill" && ! bad_card_dy_is "$pill" "$_ban" "$_cdys" && ! wrong_dy_blocked "$pill" "$_ban" "$_wbd"; then
      case " $out " in *" $pill "*) : ;; *) out="${out:+$out }$pill" ;; esac
    fi
    # 12-16 실측: 광고 카드는 '배너 위 카드' 규칙이 짚는 카드(영상 시청 등)의 바로 다음 카드다.
    # 배너 위 카드가 광고가 아니면 한 장 아래를 먼저 시도한다(가짜 적립 5/40 를 만든 위치).
    b=$(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p' | tr ',' '\n' | awk -v p="$pill" '$1+0>p+5 { print; exit }')
    if [ -n "$b" ] && [ "$b" -ge "$wlo" ] && [ "$b" -le "$whi" ]; then b=""; fi
    if [ -n "$b" ]; then
      # 12-16 실측: 캔디병 카드처럼 그림(IMGC)이 큰 카드의 버튼을 누르면 이벤트가 열린다 — 후보에서 뺀다
      case "$_im" in
        ''|none) : ;;
        *) if printf '%s' "$_im" | tr ',' '\n' | awk -v y="$b" -F: '{ if (y+0 >= $1+0 && y+0 <= $2+0) f=1 } END { exit f?0:1 }'; then b=""; fi ;;
      esac
    fi
    if [ -n "$b" ] && ! bad_card_is "$b" && ! bad_card_dy_is "$b" "$_ban" "$_cdys" && ! wrong_dy_blocked "$b" "$_ban" "$_wbd"; then
      if ! y_in_cards "$b" "$_cards"; then
        case " $deferred " in *" $b "*) : ;; *) deferred="${deferred:+$deferred }$b" ;; esac
      else
        case " $out " in *" $b "*) : ;; *) out="${out:+$out }$b" ;; esac
      fi
    fi
  fi
  # 12-16 실측: 스크롤 위치에 따라 카드1의 버튼이 422px(13.5%)까지 올라온다. 예전 하한 15% 는 그
  # 카드(광고카드일 수 있음)를 통째로 버렸다. 카드 범위(CARDS) 밖 버튼은 아래에서 후순위로 밀리므로
  # 하한을 낮춰도 오탭 위험은 그대로다.
  for b in $(printf '%s\n' "$scan" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p' | tr ',' '\n' | awk -v lo="$((H * 8 / 100))" -v hi="$hi" '$1+0>=lo && $1+0<=hi { print $1 }'); do
    n=$(printf '%s\n' $out | grep -c . || true)
    [ "${n:-0}" -ge "$max" ] && break
    case " $out " in *" $b "*) continue ;; esac
    # 상단 출금/교환 버튼 대역(y 60~65%)은 절대 누르지 않는다
    [ "$b" -ge "$wlo" ] && [ "$b" -le "$whi" ] && continue
    case "$_im" in
      ''|none) : ;;
      *) if printf '%s' "$_im" | tr ',' '\n' | awk -v y="$b" -F: '{ if (y+0 >= $1+0 && y+0 <= $2+0) f=1 } END { exit f?0:1 }'; then continue; fi ;;
    esac
    # 라이브·이벤트로 판명된 자리, 미션 카드(CARDS) 밖의 배너·이벤트 CTA 는 후순위로 민다.
    # (12-16 실측: 카드 밖 버튼 y=2638/2640/2642/2494 는 눌렀다 하면 SplashActivity 로 튀었다)
    if bad_card_is "$b" || bad_card_dy_is "$b" "$_ban" "$_cdys" || wrong_dy_blocked "$b" "$_ban" "$_wbd"; then
      continue
    fi
    if ! y_in_cards "$b" "$_cards"; then
      case " $deferred " in *" $b "*) : ;; *) deferred="${deferred:+$deferred }$b" ;; esac
      continue
    fi
    out="$out $b"
  done
  for b in $deferred; do
    n=$(printf '%s\n' $out | grep -c . || true)
    [ "${n:-0}" -ge "$max" ] && break
    case " $out " in *" $b "*) continue ;; esac
    out="${out:+$out }$b"
  done
  # 상단 출금/교환 대역은 확정 광고(ad_card_y) 경로로도 다시 들어올 수 있어 최종 출력에서도 뺀다
  out=$(printf '%s\n' $out | awk -v lo="$wlo" -v hi="$whi" 'NF && !($1+0>=lo && $1+0<=hi)' | tr '\n' ' ')
  printf '%s\n' $out | head -n "$max"
}

# 광고 카드(매일 광고 시청하기) 버튼 y 찾기 — 배너(잭팟 그림) 바로 위에서 끝나는 카드가 광고 카드다.
# 배너가 화면 밖이면 12스텝 스캔이 광고 카드에 닿지 못해 AD_STALE_SCAN 만 반복되므로(12-13),
# 지금 위치 → (없으면) 맨 위로 올린 뒤 한 스텝씩 내려가며, 구조가 맞는 첫 위치에서 멈춘다.
# 결과: 표준출력에 버튼 y, 전역 AD_SCAN/AD_BAN 에 그 스캔을 남긴다(스캔 재사용).
AD_SCAN=""; AD_BAN=-1; AD_PILL=""
AD_CONFIRMED=0
AD_NO_CARD_STREAK=0
AD_PAUSED_UNTIL=0
SHADE_FAIL_STREAK=0
find_ad_card_pill() { # [max_steps] — 결과는 전역 AD_PILL/AD_SCAN/AD_BAN (서브셸 금지: 직접 호출)
  local max="${1:-20}" i=0 scan pill _wban _wbd _k
  AD_PILL=""
  while :; do
    scan=$(analyze_screen || true)
    _k=$(scan_kind "$scan")
    # 0101a: 리워드 페이지(REWARD_*)가 아니면 더 스크롤하지 않고 즉시 중단한다.
    #   (01-01 실측: 광고 카드가 사라진 리워드 페이지에서 20스텝을 밀면 피드까지 넘어가고,
    #    피드에서 계속 스와이프해 영상이 바뀌며 BLIND_SCAN_FAIL 복구가 꼬였다)
    case "$_k" in
      REWARD_MAIN|REWARD_SCROLL) ;;
      ERR*) [ "$i" -ge 2 ] && break ;;
      *) break ;;
    esac
    pill=""
    _wban=""
    case "$scan" in
      ERR=*) : ;;
      *) pill=$(ad_pill "$scan" || true); _wban=$(scan_ban "$scan") ;;
    esac
    if [ -n "$pill" ] && ! bad_card_is "$pill"; then
      # 1227a: 같은 스크롤 구역에서 검색 오탭으로 기억된 자리면 그 레이아웃을 건너뛰고 더 내려가 찾는다
      _wbd=$(wrong_slot_blocked_dys "$scan" "$_wban" 2>/dev/null || true)
      if ! wrong_dy_blocked "$pill" "$_wban" "$_wbd"; then
        AD_SCAN="$scan"; AD_BAN="$_wban"; AD_PILL="$pill"
        return 0
      fi
    fi
    i=$((i + 1))
    [ "$i" -gt "$max" ] && break
    if [ "$i" -eq 1 ]; then
      rewards_scroll_top
    else
      # 카드 여백(4%W)에서 짧고 느리게 — 카드 안 가로 스크롤에 먹히지 않게(12-13 실측)
      swipe $((W * 4 / 100)) $((H * 60 / 100)) $((W * 4 / 100)) $((H * 45 / 100)) 700
    fi
    sleep 1.0
  done
  AD_SCAN="$scan"; AD_BAN=$(scan_ban "$scan" 2>/dev/null || echo -1)
  return 1
}

# 광고 닫기 — 글자 덤프가 죽어 있어도 픽셀만으로 끝까지 간다 (12-13 실측 경로)
#   ① 광고 우상단 ×(ADX) → ② '광고 시청하고 추가 리워드 받기' 팝업은 '나중에 하기'(50%,61.35%)
#   ③ 일반 리워드 모달은 CLOSE_C → ④ 그래도 리워드가 아니면 뒤로가기
blind_ad_close() { # 0=리워드 복귀 확인, 1=실패
  local try=0 scan kind adx modalc adbar c fg act
  while [ "$try" -lt 7 ]; do
    try=$((try + 1))
    fg=$(fg_pkg)
    if [ -n "$fg" ] && [ "$fg" != "$PKG" ] && ! is_ad_pkg "$fg" && [ "$fg" != "unknown" ] && [ "$fg" != "com.android.systemui" ] && ! is_launcher_pkg "$fg"; then
      log INFO "광고 닫기 중 사용자 앱 전환($fg) — 즉시 중단"
      return 1
    fi
    scan=$(analyze_screen || true)
    kind=$(printf '%s\n' "$scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
    adx=$(printf '%s\n' "$scan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
    modalc=$(printf '%s\n' "$scan" | sed -n 's/.*MODALC=\([01]\).*/\1/p')
    adbar=$(printf '%s\n' "$scan" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
    fg=$(fg_pkg)
    act=$(fg_act)
    if [ "$kind" = "REWARD_MAIN" ] || { [ "$kind" = "REWARD_SCROLL" ] && [ "$fg" = "$PKG" ]; }; then
      return 0
    fi
    # KCP 본인인증 팝업(교환 센터) — ADBAR=1 · MODALC=0 이라 광고 닫기 좌표를 누르면 안 된다
    if [ "$(scan_kcp "$scan")" = "1" ]; then
      log INFO "KCP 본인인증 팝업 → 나중에로 닫고 복귀 (${try}번째)"
      fb_send "KCP_MODAL_IN_ADCLOSE try=$try"
      dismiss_kcp_modal || true
      recover_from_withdraw || true
      continue
    fi
    if is_ad_activity "$act"; then
      # 추가 리워드 팝업(광고 위 흰 카드)이 떠 있으면 '나중에 하기'
      if [ "$modalc" = "1" ] && [ "$adbar" = "1" ]; then
        log INFO "추가 리워드 팝업 → 나중에 하기 (${try}번째)"
        fb_send "AD_EXTRA_POPUP_SKIP try=$try"
        tap $((W * 50 / 100)) $((H * 6135 / 10000)); sleep 2
        continue
      fi
      # 12-16 실측: 리워드 광고(RewardAdActivity) 화면의 ×는 (92.5%, 7.3%) = (1332,228) 고정이다.
      # 픽셀 분석은 ADX 를 못 잡고 CLOSE 를 45px 비껴 잡아서, 광고 화면일 때는 실측 좌표로 바로 닫는다.
      log INFO "광고 화면(RewardAdActivity) — × 실측 좌표 탭 (${try}번째)"
      fb_send "AD_CLOSE_TAP x=rewardad_fixed try=$try"
      tap $((W * 925 / 1000)) $((H * 73 / 1000)); sleep 2.5
      continue
    fi
    # ② 광고 위 흰 카드 = "광고 시청하고 추가 리워드 받기" → 나중에 하기
    if [ "$modalc" = "1" ] && [ "$adbar" = "1" ]; then
      log INFO "추가 리워드 팝업 → 나중에 하기 (${try}번째)"
      fb_send "AD_EXTRA_POPUP_SKIP try=$try"
      tap $((W * 50 / 100)) $((H * 6135 / 10000)); sleep 2
      continue
    fi
    # ① 광고 화면 우상단 ×
    if [ -n "$adx" ]; then
      log INFO "광고 × 탭 $adx (${try}번째)"
      fb_send "AD_CLOSE_TAP x=$adx try=$try"
      tap ${adx%,*} ${adx#*,}; sleep 2.5
      continue
    fi
    # ①-b × 글리프를 못 찾았지만 광고 화면(검정 띠)이면 실측 좌표(92.5%,7.3% = 1332,228)
    if [ "$adbar" = "1" ] && [ "$modalc" != "1" ]; then
      log INFO "광고 화면(× 미검출) — 실측 좌표 탭 (${try}번째)"
      fb_send "AD_CLOSE_TAP x=fixed try=$try"
      tap $((W * 925 / 1000)) $((H * 73 / 1000)); sleep 2.5
      continue
    fi
    # ③ 일반 리워드 모달(중앙 아래 × → 나중에 하기 자리)
    if [ "$kind" = "POPUP_MODAL" ]; then
      c=$(printf '%s\n' "$scan" | sed -n 's/.*CLOSE_C=\([0-9]*,[0-9]*\).*/\1/p')
      if [ -n "$c" ]; then tap ${c%,*} ${c#*,}; else tap $((W * 50 / 100)) $((H * 6135 / 10000)); fi
      sleep 2; continue
    fi
    # ④ 이벤트·검색·스토어 등 다른 화면
    back; sleep 1.5
  done
  return 1
}

# 픽셀로 찾은 타임혜택 슬롯을 눌러 받고, 앱 카드 수치로 확인한다
blind_time_tap() {
  local y="$1" before after
  [ -n "$y" ] || return 1
  reward_sync_from_app || true
  before="$REWARDS_TODAY"
  tap $((W * 81 / 100)) "$y"
  sleep 2
  ensure_reward_main >/dev/null || true
  ui_refresh || true
  reward_sync_from_app || true
  after="$REWARDS_TODAY"
  LAST_BLIND_REW_TS=$(now_s)
  if [ "$after" != "$before" ]; then
    REWARDS=$((REWARDS + 1))
    log INFO "타임혜택 수령 y=$y (오늘 ${after}/${DAILY_REWARD_MAX})"
    fb_send "REWARD_OK src=blind y=$y today=$after/$DAILY_REWARD_MAX"
  else
    log INFO "타임혜택 탭 y=$y — 앱 카운터 변화 미확인 (${after}/${DAILY_REWARD_MAX})"
    fb_send "REWARD_BLIND_TAP y=$y today=$after/$DAILY_REWARD_MAX"
  fi
  return 0
}

reward_blind_flow() {
  user_using_other_app && return 2
  local scan="" kind="" ban="-1" slots="" fhash="" _i=0
  scan=$(analyze_screen) || { [ $? -eq 2 ] && return 2; scan="$scan"; }
  # KCP 본인인증 팝업이면 '나중에'로 닫고(계속 금지) 교환 센터면 리워드로 복귀
  if kcp_guard "$scan"; then scan="$KCP_LAST_SCAN"; fi
  kind=$(scan_kind "$scan")
  ban=$(scan_ban "$scan")
  slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
  fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')

  # 검색 화면이면 먼저 빠져나온다 (오탭·앱 재시작으로 검색 화면에 남는 경우가 있다)
  if is_search_screen; then
    log WARN "검색 화면에 있음 → 리워드로 복귀"
    fb_send "RECOVER_FROM_SEARCH"
    back; sleep 1.2; back; sleep 1.5
    tap_rewards_tab; sleep 3
    close_popups
    scan=$(analyze_screen) || scan="$scan"
    kind=$(scan_kind "$scan")
    ban=$(scan_ban "$scan")
    slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
    fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
  fi

  if [ "$kind" = "POPUP_MODAL" ]; then
    # 모달은 back 으로 안 닫히는 경우가 많다(리워드 팝업). 중앙 아래 × → 글자(나중에 하기/확인) → 실측 50%,70% → back 순서
    local _m=0
    while [ "$kind" = "POPUP_MODAL" ] && [ "$_m" -lt 3 ]; do
      _m=$((_m + 1))
      _pc=$(printf '%s\n' "$scan" | sed -n 's/.*CLOSE_C=\([0-9]*,[0-9]*\).*/\1/p')
      if [ "$(scan_kcp "$scan")" = "1" ]; then
        tap $((W * 50 / 100)) $((H * 599 / 1000))   # KCP 본인인증 → '나중에' ( '계속' 금지)
      elif [ -n "$_pc" ]; then
        tap ${_pc%,*} ${_pc#*,}
      elif ui_refresh && { tap_text "나중에 하기" exact || tap_text "나중에" exact || tap_text "확인하기" exact || tap_text "확인" exact || tap_text "닫기" exact; }; then
        :
      elif [ "$_m" -eq 1 ]; then
        tap $((W * 50 / 100)) $((H * 538 / 1000))
      else
        tap $((W * 50 / 100)) $((H * 703 / 1000))
      fi
      sleep 1.5
      scan=$(analyze_screen) || scan="$scan"
      kind=$(scan_kind "$scan")
      if [ "$kind" = "POPUP_MODAL" ]; then
        back; sleep 1.2
        scan=$(analyze_screen) || scan="$scan"
        kind=$(scan_kind "$scan")
      fi
    done
    ban=$(scan_ban "$scan")
    slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
    fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
  fi

  # 모달을 닫았는데 그 화면이 교환 센터(KCP 팝업이 떠 있던 서브 화면)면 리워드로 복귀한다
  if kcp_guard "$scan"; then
    scan="$KCP_LAST_SCAN"; kind=$(scan_kind "$scan"); ban=$(scan_ban "$scan")
    slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
    fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
  fi
  case "$kind" in REWARD_MAIN|REWARD_SCROLL) ;; *)
    if [ "${UI_OK:-0}" = "1" ] && ui_refresh && [ "$(wrong_screen_kind)" = "withdraw" ]; then
      log WARN "교환 센터(withdraw) 화면 → 리워드 복귀"
      fb_send "RECOVER_FROM_WITHDRAW"
      recover_from_withdraw || true
      scan=$(analyze_screen || true); kind=$(scan_kind "$scan"); ban=$(scan_ban "$scan")
      slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
      fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
    fi ;;
  esac

  # 글자 기반 미션 한 바퀴 (출석·내일 예약·20분 혜택·검색 6회·시간당 추가 보상).
  # 화면을 움직이므로 배너·슬롯 판정보다 먼저 돌리고, 광고 직전에 다시 스캔한다.
  rewards_text_pass || true
  # 글자 덤프가 막혀 있으면(UI_OK=0) 내일 리워드 예약을 픽셀(회색 박스 + 주황 버튼)로 처리한다
  if [ "${UI_OK:-0}" != "1" ]; then reserve_blind_flow || true; fi
  scan=$(analyze_screen || true)
  if kcp_guard "$scan"; then scan="$KCP_LAST_SCAN"; fi
  kind=$(scan_kind "$scan")
  ban=$(scan_ban "$scan")
  slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
  fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')

  # ── 40/40 완주 후에는 20스텝 광고 헛스캔을 생략하고 타임혜택만 처리 (12-20 실측 개선) ──
  local _ad_synced=0 _now_ad
  _now_ad=$(now_s)
  if [ "$AD_MODE" = "off" ] || [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ] || [ "$_now_ad" -lt "${AD_PAUSED_UNTIL:-0}" ]; then
    if [ "$_now_ad" -lt "${AD_PAUSED_UNTIL:-0}" ]; then
      if [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ] && [ $(( _now_ad - ${LAST_BLIND_REW_TS:-0} )) -ge "$REWARD_INTERVAL" ]; then
        pixel_reward_sweep || true
      fi
      back_to_feed; set_phase feed
      return 0
    fi
    if ui_refresh_opt && ad_sync_from_app; then _ad_synced=1; fi
    [ "${UI_OK:-0}" = "1" ] && { points_balance_sync || true; }   # 1228a: 포인트 잔액
    if [ "$AD_MODE" != "off" ] && [ "$_ad_synced" = "1" ] && [ "${UI_OK:-0}" = "1" ] && [ "${AD_FULL_APP:-1}" = "0" ] && [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ]; then
      log INFO "앱 실제 카운터 미완료 확인 — 오늘 광고 다시 시작"
      fb_send "AD_APP_RESET was=$ADS_TODAY/$DAILY_AD_MAX"
      ADS_TODAY=0; save_daily
    else
      if [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ] && [ $(( $(now_s) - ${LAST_BLIND_REW_TS:-0} )) -ge "$REWARD_INTERVAL" ]; then
        if [ "${UI_OK:-0}" = "1" ]; then
          claim_time_benefit || pixel_reward_sweep || true
        else
          pixel_reward_sweep || true
        fi
      fi
      back_to_feed; set_phase feed
      return 0
    fi
  fi

  # ── 광고 카드(매일 광고 시청하기) 찾기 ─────────────────────────────────────
  # 예전에는 '맨 위로 올린 뒤 12스텝'만 훑었다. 12-13 화면은 광고 카드가 그보다 아래에 있어
  # 스캔이 닿지 못했고, 배너(시안색 그림)가 걸린 엉뚱한 위치에서 멈춰 AD_STALE_SCAN 만 반복했다.
  # 지금 위치 → (없으면) 맨 위 → 한 스텝씩 내려가며 구조가 맞는 첫 위치에서 멈춘다(최대 20스텝).
  local ad_y="" ad_st="" rew_y="" rew_st="" _pin
  find_ad_card_pill 20 >/dev/null || true
  _pin="${AD_PILL:-}"
  if [ -n "$_pin" ]; then
    ad_y="$_pin"; ad_st="O"
    scan="$AD_SCAN"; ban="${AD_BAN:--1}"
    kind=$(scan_kind "$scan")
    slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
    fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
    # 광고 카드 3칸 위 = 20분 타임혜택 후보(있으면 광고 뒤에 함께 받는다)
    local _above _idx _rs
    _above=$(printf '%s\n' "$slots" | tr ',' '\n' | awk -F: -v b="${ban:-99999}" '$1 < b { print $0 }')
    _idx=$(printf '%s\n' "$_above" | awk -F: -v y="$ad_y" '$1+0 == y+0 { print NR; exit }')
    if [ -n "$_idx" ] && [ "$_idx" -ge 4 ] 2>/dev/null; then
      _rs=$(printf '%s\n' "$_above" | sed -n "$(( _idx - 3 ))p")
      if [ "${_rs#*:}" = "O" ]; then
        rew_y="${_rs%:}"; rew_st="O"
        [ "${rew_y:-0}" -ge $((H * 18 / 100)) ] 2>/dev/null || { rew_y=""; rew_st=""; }
      fi
    fi
    log INFO "광고 카드 버튼 y=$ad_y (배너 y=${ban})"
    fb_send "AD_CARD_FOUND y=$ad_y ban=${ban} $(printf '%s' "$scan" | cut -c1-190)"
    blind_bsf_reset   # 0101a: 광고 카드를 다시 찾았으면 BLIND_SCAN_FAIL 연속 횟수 초기화
  fi

  if [ -z "$ad_y" ]; then
    # 광고 카드는 못 찾았지만 '카드가 있는' 리워드 페이지면 앱을 재시작하지 않고 이번 사이클만 건너뛴다.
    # 회색 슬롯만 잡히고 카드가 없는 화면(알림창·퀵세팅 등)은 리워드 페이지로 인정하지 않고 복구 경로로 보낸다.
    case "$(scan_kind "$scan")" in
      REWARD_MAIN|REWARD_SCROLL)
        if scan_is_reward_page "$scan"; then
          AD_NO_CARD_STREAK=$(( ${AD_NO_CARD_STREAK:-0} + 1 ))
          log WARN "광고 카드(배너 위 카드) 미검출 — 다음 사이클에 다시 훑는다 (streak=$AD_NO_CARD_STREAK)"
          fb_send "AD_NO_CARD streak=$AD_NO_CARD_STREAK $(printf '%s' "$scan" | cut -c1-175)"
          if [ "$AD_NO_CARD_STREAK" -ge 2 ]; then
            local _ncs=$AD_NO_CARD_STREAK _bh _ah _bhs _as
            _bh=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
            log WARN "AD_NO_CARD ${_ncs}연속 — 이벤트·모달 탈출(back) 후 리워드 화면 재정렬"
            fb_send "AD_NO_CARD_RECOVER n=$_ncs"
            close_shade >/dev/null 2>&1 || true
            # 12-16 실측: 캔디병 이벤트는 뒤의 리워드 페이지가 비쳐 스캔이 리워드(REWARD_SCROLL)로
            # 읽힌다. 이때 포인트 탭을 먼저 누르면 모달 안 버튼을 눌러 더 깊이 들어간다 — back 이 먼저다.
            back; sleep 1.6
            _as=$(analyze_screen || true)
            _ah=$(printf '%s\n' "$_as" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
            _bhs=$(scan_kind "$_as")
            if [ -n "$_ah" ] && [ "$_ah" != "$_bh" ]; then
              log INFO "이벤트·모달 탈출 (KIND=$_bhs HASH $_bh → $_ah)"
              fb_send "AD_NO_CARD_ESCAPE kind=$_bhs from=$_bh to=$_ah"
              case "$_bhs" in REWARD_MAIN|REWARD_SCROLL) scan="$_as" ;; esac
            fi
            ensure_reward_main >/dev/null 2>&1 || true
            find_ad_card_pill 6 >/dev/null 2>&1 || true
            if [ -n "${AD_PILL:-}" ]; then
              AD_NO_CARD_STREAK=0
              blind_bsf_reset
              log INFO "복구 후 광고 카드 발견 y=$AD_PILL"
              fb_send "AD_NO_CARD_RECOVERED n=$_ncs y=$AD_PILL"
            elif [ "$_ncs" -ge 3 ]; then
              AD_NO_CARD_STREAK=0
              local _cd; _cd=$(ad_fallback_cooldown)
              AD_PAUSED_UNTIL=$(( $(now_s) + _cd ))
              log WARN "AD_NO_CARD ${_ncs}연속 — ${_cd}초 광고 쿨다운 후 피드 스와이프·타임혜택 모드 전환"
              fb_send "AD_FEED_FALLBACK today=$ADS_TODAY/$DAILY_AD_MAX reason=AD_NO_CARD n=$_ncs cooldown=${_cd}s"
              FALLBACK_CNT=$((FALLBACK_CNT + 1))
              pixel_reward_sweep || true
              back_to_feed; set_phase feed
              return 0
            fi
          fi
          back_to_feed
          set_phase feed
          return 3
        fi
        ;;
    esac
    # 0101a: 여기서부터 블라인드 복구 구간. `scan` 은 find_ad_card_pill 들어가기 전 스캔이라
    #   화면이 이미 바뀌었을 수 있다 — 지금 화면은 마지막 스캔 AD_SCAN 을 우선 쓴다.
    local _bs_cscan _bs_streak _bs_kind _bs_adx _bs_adbar _bs_act _bs_search=0 _bs_action
    _bs_cscan="${AD_SCAN:-}"; [ -n "$_bs_cscan" ] || _bs_cscan="$scan"
    log WARN "배너·슬롯 미검출 ($_bs_cscan) — 글자 기반으로 계속"
    fb_send "BLIND_SCAN_FAIL ${_bs_cscan:-none}"
    fb_upload_live_screen "BLIND_SCAN_FAIL ${_bs_cscan:-none}" &
    # 카드가 바뀌어 배너가 화면에 없어도, 글자로 리워드 화면임이 확인되면 돌아가 앱 재시작 없이 계속한다
    if ui_refresh && on_rewards; then
      ad_sync_from_app || true
      if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
        local ad_rc=0 ad_batch
        ad_batch=$((DAILY_AD_MAX - ADS_TODAY)); [ "$ad_batch" -gt 5 ] && ad_batch=5
        daily_ads "$ad_batch"; ad_rc=$?
        back_to_feed; set_phase feed
        [ "$ad_rc" -eq 1 ] && return 1
        [ "$ad_rc" -eq 2 ] && return 3
      fi
      back_to_feed; set_phase feed
      return 0
    fi
    # ── 0101a: BLIND_SCAN_FAIL 연속 3회 → 20스텝 스캔·앱 재시작을 반복하지 않고
    #    백오프 쿨다운(600→1200→1800초)으로 피드 스와이프·타임혜택 모드 전환 ──
    BLIND_BSF_N=""
    if ! blind_bsf_bump; then
      blind_bsf_reset
      AD_NO_CARD_STREAK=0
      rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" "$STATE_DIR/ad_no_slot_streak" "$STATE_DIR/blind_empty_streak" 2>/dev/null || true
      local _bcd; _bcd=$(ad_fallback_cooldown)
      AD_PAUSED_UNTIL=$(( $(now_s) + _bcd ))
      log WARN "BLIND_SCAN_FAIL ${BLIND_BSF_N}연속 — ${_bcd}초 광고 쿨다운 후 피드 스와이프·타임혜택 모드 전환"
      fb_send "AD_FEED_FALLBACK today=$ADS_TODAY/$DAILY_AD_MAX reason=BLIND_SCAN_FAIL n=$BLIND_BSF_N cooldown=${_bcd}s"
      FALLBACK_CNT=$((FALLBACK_CNT + 1))
      pixel_reward_sweep || true
      back_to_feed; set_phase feed
      return 0
    fi
    _bs_kind=$(printf '%s\n' "$_bs_cscan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
    _bs_adx=$(printf '%s\n' "$_bs_cscan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
    _bs_adbar=$(printf '%s\n' "$_bs_cscan" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
    _bs_act=$(fg_act 2>/dev/null || true)
    is_search_screen && _bs_search=1
    _bs_action=$(blind_scan_action "$_bs_cscan" "$_bs_act" "$_bs_search")
    case "$_bs_action" in
      search)
        log WARN "검색 화면 감지(BLIND_SCAN_FAIL) → 뒤로가기 후 리워드 복귀"
        back; sleep 1.2
        ;;
      feed)
        # 0101a: 피드 상단 검색 돋보기(ADX 1342,224)를 광고 ×로 오인해 검색을 열던 오탭 차단 — 광고 닫기 대신 포인트 탭 재진입
        log WARN "피드/메인 화면(BLIND_SCAN_FAIL act=${_bs_act##*/} adbar=${_bs_adbar:-0} adx=${_bs_adx:-none}) — 광고 닫기 생략, 포인트 탭 재진입"
        fb_send "BLIND_FEED_SKIP act=${_bs_act##*/} adbar=${_bs_adbar:-0} adx=${_bs_adx:-none}"
        tap_rewards_tab; sleep 3
        ;;
      adclose|modal)
        log WARN "광고/모달 화면 잔류(BLIND_SCAN_FAIL act=${_bs_act##*/} adbar=${_bs_adbar:-0} adx=${_bs_adx:-none}) → blind_ad_close"
        fb_send "BLIND_AD_CLOSE adbar=${_bs_adbar:-0} adx=${_bs_adx:-none} act=${_bs_act##*/}"
        blind_ad_close || true
        ;;
      adx)
        log WARN "광고/서브 화면 잔류(BLIND_SCAN_FAIL adbar=${_bs_adbar:-0} adx=${_bs_adx:-none}) → 닫기 시도"
        fb_send "BLIND_AD_CLOSE adbar=${_bs_adbar:-0} adx=${_bs_adx:-none} act=${_bs_act##*/}"
        local _bs_bh _bs_as _bs_ah
        _bs_bh=$(printf '%s\n' "$_bs_cscan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
        if [ -n "$_bs_adx" ]; then tap "${_bs_adx%,*}" "${_bs_adx#*,}"; else back; fi
        sleep 1.8
        # 0101a: 탭/back 뒤 화면 해시가 그대로면 같은 자리를 또 누르지 않고 back
        _bs_as=$(analyze_screen || true)
        _bs_ah=$(printf '%s\n' "$_bs_as" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
        if [ -n "$_bs_ah" ] && [ "$_bs_ah" = "$_bs_bh" ]; then
          log INFO "광고 닫기 시도 후 화면 무변화 — back"
          fb_send "BLIND_AD_CLOSE_BACK adx=${_bs_adx:-none}"
          back; sleep 1.2
        fi
        ;;
      back)
        back; sleep 1.2
        ;;
      *)
        : ;;
    esac
    ensure_reward_main >/dev/null || true
    # 0101a: 복구 확인은 픽셀 스캔을 우선한다. UI_OK=0(블라인드)에서는 ui_refresh && on_rewards 가 항상 거짓이라
    #   실제로 리워드 화면으로 돌아왔는데도 매번 앱을 force-stop·재시작하던 것이 정체 루프의 한 축이었다.
    local _bs_rec _bs_rk
    _bs_rec=$(analyze_screen || true)
    _bs_rk=$(scan_kind "$_bs_rec")
    case "$_bs_rk" in
      REWARD_MAIN|REWARD_SCROLL)
        log INFO "리워드 화면 복귀 확인(픽셀 kind=$_bs_rk) — 앱 재시작 없이 다음 사이클 재시도"
        fb_send "BLIND_RECOVERED kind=$_bs_rk n=$BLIND_BSF_N"
        return 3
        ;;
    esac
    if ui_refresh_opt && on_rewards; then
      back_to_feed; set_phase feed
      return 0
    fi
    log WARN "리워드 화면 복구 실패 — 앱 재시작"
    A shell am force-stop "$PKG" >/dev/null 2>&1 || true
    sleep 2
    launch_tiktok; sleep 4
    tap_rewards_tab; sleep 4
    return 4
  fi

  # 1) 매일 광고 시청하기 — 글자(카드 수치·카드 버튼) 기반.
  #    슬롯 순서로 찍는 픽셀 후보 탭은 잭팟·상자·검색을 눌러 이벤트 화면을 여는 원인이라 기본 꺼둔다.
  local _ad_synced=0
  if ui_refresh_opt && ad_sync_from_app; then _ad_synced=1; fi
  [ "${UI_OK:-0}" = "1" ] && { points_balance_sync || true; }   # 1228a: 포인트 잔액
  # 앱 카드는 0/40식으로 다시 시작되는데 우리 카운터만 40에 머무를 수 있다(12-13 실제 발생).
  # 단, 블라인드(UI_OK!=1) 또는 광고 카드 미검출(_ad_synced!=1) 상태에서 기본값(AD_FULL_APP=0)으로
  # 40/40을 리셋하면 완주 후에도 무한 헛스캔에 빠진다(12-19 실측).
  # UI_OK=1 & _ad_synced=1로 앱의 실제 (N/40회)가 아직 미완료(AD_FULL_APP=0)임을 확인한 경우에만 재시작한다.
  if [ "$AD_MODE" != "off" ] && [ "$_ad_synced" = "1" ] && [ "${UI_OK:-0}" = "1" ] && [ "${AD_FULL_APP:-1}" = "0" ] && [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ]; then
    local _ap
    _ap=$(ad_card_pill "$scan")
    if [ -n "$_ap" ]; then
      log INFO "앱 실제 카운터 미완료 확인(y=$_ap) — 오늘 광고 다시 시작"
      fb_send "AD_APP_RESET was=$ADS_TODAY/$DAILY_AD_MAX"
      ADS_TODAY=0; save_daily
    fi
  fi
  if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
    log INFO "매일 광고 진행 ${ADS_TODAY}->$((ADS_TODAY + 1))/${DAILY_AD_MAX}"
    local used_text=0 _sc=0 _scrolled=0
    ad_tap_button_text && used_text=1
    # 덤프가 죽어 있는 화면에서 먼저 스크롤하면 픽셀로 잡아 둔 광고 카드 좌표가 통째로 밀린다.
    # 갱신이 될 때만(글자를 읽을 수 있을 때만) 내려가며 다시 찾는다.
    while [ "$used_text" != "1" ] && [ "$_sc" -lt 3 ]; do
      _sc=$((_sc + 1))
      ui_refresh_opt || break
      on_rewards || break
      ad_tap_button_text && { used_text=1; break; }
      scroll_content_up; _scrolled=1; sleep 1.2
    done
    # 1229b: 실제로 스크롤했을 때만 다시 찾는다. 덤프 실패로 바로 빠져나온 경우 화면이 그대로라
    # 재탐색(find_ad_card_pill 20)이 통째로 헛수고였다.
    if [ "$used_text" != "1" ] && [ "$_scrolled" = "1" ]; then
      # 글자 탐색으로 화면이 움직였으면 광고 카드 위치를 새로 잡는다(낡은 좌표로 탭하지 않게)
      find_ad_card_pill 20 >/dev/null || true
      if [ -n "${AD_PILL:-}" ]; then
        ad_y="$AD_PILL"; scan="$AD_SCAN"; ban="${AD_BAN:--1}"
        kind=$(scan_kind "$scan")
        slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
        fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
        log INFO "글자 탐색 뒤 광고 카드 재확인 y=$ad_y (배너 y=$ban)"
      else
        ad_y=""
      fi
    fi
    if [ -z "$ad_y" ]; then
      log INFO "광고 카드 위치 재확인 실패 — 다음 사이클"
      fb_send "AD_CARD_MOVED"
      return 3
    fi
    if [ "$used_text" = "1" ]; then
      sleep 3
      if is_search_screen; then
        log WARN "매일 광고 글자 탭 → 검색 화면(오탭) — 되돌림"
        fb_send "AD_BLIND_WRONG_SLOT y=text"
        WRONG_SLOT_CNT=$((WRONG_SLOT_CNT + 1))
        back; sleep 1.2; back; sleep 1.5
        used_text=0
      else
        # 글자로 찾아 눌렀어도 진짜 광고(RewardAdActivity)인지 확인한다.
        # 12-16 실측: 리워드 페이지의 다른 카드를 누르면 라이브·이벤트 화면이 열려 광고처럼 보였다.
        local _tact
        if _tact=$(ad_wait_start 6); then
          AD_CONFIRMED=1
          log INFO "매일 광고 글자 탭 (act=${_tact##*/})"
          fb_send "AD_ACT_CONFIRMED y=text act=${_tact##*/}"
          ad_y="text"
        else
          log WARN "매일 광고 글자 탭 → 광고 아님(${_tact##*/}) — 되돌리고 다음 사이클"
          fb_send "AD_BLIND_NOT_AD y=text act=${_tact##*/}"
          NOT_AD_CNT=$((NOT_AD_CNT + 1))
          back; sleep 1.2; back; sleep 1.5
          used_text=0
          return 3
        fi
      fi
    fi
    if [ "$used_text" != "1" ] && [ "${AD_BLIND_CANDIDATES:-1}" != "1" ]; then
      # 글자로 카드 버튼을 못 찾으면 daily_ads(같은 글자 기반, 스크롤·검증 포함)로 넘긴다
      local ad_rc=0 ad_n=2
      [ "$AD_PRIORITY" = "1" ] && { ad_n=$((DAILY_AD_MAX - ADS_TODAY)); [ "$ad_n" -gt 3 ] && ad_n=3; }
      log INFO "매일 광고 카드 버튼 미검출 — daily_ads 위임 (${ad_n}회)"
      daily_ads "$ad_n"; ad_rc=$?
      back_to_feed; set_phase feed
      [ "$ad_rc" -eq 1 ] && return 1
      [ "$ad_rc" -eq 2 ] && return 3
      return 0
    fi
    if [ "$used_text" = "1" ]; then
      local cand="" cand_n=1 c_i=0 cy=0 started=1 wrong=0 sk_zone=0 sk_btn=0 sk_popup=0 sk_bad=0
    else
      local cand cand_n=0 c_i=0 cy=0 started=0 wrong=0 sk_zone=0 sk_btn=0 sk_popup=0 sk_bad=0
      AD_CONFIRMED=0
      cand=$(ad_candidates "$scan" 5)
      if [ -z "$cand" ]; then
        local _nss=0
        _nss=$(cat "$STATE_DIR/ad_no_slot_streak" 2>/dev/null || echo 0)
        case "$_nss" in ''|*[!0-9]*) _nss=0 ;; esac
        _nss=$((_nss + 1))
        printf '%s' "$_nss" >"$STATE_DIR/ad_no_slot_streak" 2>/dev/null || true
        log INFO "광고 후보 버튼 없음 (${_nss}연속) — 픽셀 리워드 스위프"
        fb_send "AD_BLIND_NO_SLOT n=$_nss"
        NO_SLOT_CNT=$((NO_SLOT_CNT + 1))
        pixel_reward_sweep || true
        # 12-27 1227a: 3연속이어도 바로 30분 쿨다운하지 않는다. 포인트 탭으로 리워드 화면을 다시 열어
        # 스크롤을 초기화하고 한 번 더 스캔한다(최대 2회: _nss=3·4). 그래도 없으면(_nss>=5) 쿨다운.
        if [ "$(ad_no_slot_stage "$_nss")" = "reseek" ]; then
          log INFO "AD_BLIND_NO_SLOT ${_nss}연속 — 쿨다운 대신 포인트 탭 재진입 후 재스캔"
          fb_send "AD_BLIND_NO_SLOT_RESEEK n=$_nss"
          tap_rewards_tab; sleep 3
          scan=$(analyze_screen || true)
          if kcp_guard "$scan"; then scan="$KCP_LAST_SCAN"; fi
          kind=$(scan_kind "$scan"); ban=$(scan_ban "$scan")
          slots=$(printf '%s\n' "$scan" | sed -n 's/.*SLOTS=\([^ ]*\).*/\1/p')
          fhash=$(printf '%s\n' "$scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
          cand=$(ad_candidates "$scan" 5)
          if [ -n "$cand" ]; then
            printf '0' >"$STATE_DIR/ad_no_slot_streak" 2>/dev/null || true
            log INFO "포인트 탭 재진입 후 광고 후보 회복 — $(printf '%s' "$cand" | tr ' \n' ',')"
            fb_send "AD_BLIND_NO_SLOT_RECOVERED n=$_nss cand=$(printf '%s' "$cand" | tr ' \n' ',')"
          fi
        fi
        if [ -z "$cand" ]; then
          if [ "$(ad_no_slot_stage "$_nss")" = "cooldown" ]; then
            local _cd; _cd=$(ad_fallback_cooldown)
            AD_NO_CARD_STREAK=0
            AD_PAUSED_UNTIL=$(( $(now_s) + _cd ))
            rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" "$STATE_DIR/ad_no_slot_streak" 2>/dev/null || true
            log INFO "AD_BLIND_NO_SLOT ${_nss}연속 — ${_cd}초 광고 쿨다운 후 피드 스와이프 복귀"
            fb_send "AD_FEED_FALLBACK today=$ADS_TODAY/$DAILY_AD_MAX reason=NO_SLOT n=$_nss cooldown=${_cd}s"
            FALLBACK_CNT=$((FALLBACK_CNT + 1))
            back_to_feed; set_phase feed
            return 0
          fi
          return 3
        fi
      fi
      rm -f "$STATE_DIR/ad_no_slot_streak" 2>/dev/null || true
      # 12-16 실측: 후보 y 는 스캔이 멈춘 스크롤 위치마다 달라진다(±170px). 그래서 '전부 광고 아님'이라도
      # 사이클을 통째로 건너뛰지 않는다(진짜 광고 카드가 다른 위치에 있을 수 있다) — 순서만 뒤로 밀어 둔다.
      started=0
    fi
    # 이번 사이클에서 '광고 아님'으로 확인된 자리·미션 카드 범위를 들고 다니며 후보를 줄인다
    local _bad_this="" _cards_in _bx _skip
    _cards_in=$(printf '%s\n' "$scan" | sed -n 's/.*CARDS=\([^ ]*\).*/\1/p')
    for cy in $cand; do
      [ "$c_i" -ge 5 ] && break
      c_i=$((c_i + 1))
      cand_n=$((cand_n + 1))
      # 이미 '광고 아님'으로 확인된 자리(±tolerance)는 같은 사이클에서 다시 누르지 않는다
      _skip=0
      for _bx in $_bad_this; do
        near_y "$cy" "$_bx" && { _skip=1; break; }
      done
      if [ "$_skip" = "1" ]; then
        log INFO "후보 y=$cy — 이번 사이클에서 광고 아님으로 확인된 자리, 건너뜀"
        sk_bad=$((sk_bad + 1))
        continue
      fi
      # 탭 직전에 다시 스캔해 화면이 리워드인지, 이번 후보(cy) 근처에 주황 버튼이 남아있는지 확인한다
      local _fresh _fbtns _fkind
      _fresh=$(analyze_screen || true)
      if kcp_guard "$_fresh"; then _fresh="$KCP_LAST_SCAN"; fi
      _fkind=$(scan_kind "$_fresh")
      case "$_fkind" in
        REWARD_MAIN|REWARD_SCROLL) ;;
        *)
          sleep 1.2; _fresh=$(analyze_screen || true)
          if kcp_guard "$_fresh"; then _fresh="$KCP_LAST_SCAN"; fi
          _fkind=$(scan_kind "$_fresh")
          ;;
      esac
      case "$_fkind" in
        REWARD_MAIN|REWARD_SCROLL) ;;
        *)
          log WARN "탭 직전 화면이 리워드가 아님(${_fkind:-?}) — 리워드 복귀 시도"
          fb_send "AD_STALE_SCAN $(printf '%s' "$_fresh" | cut -c1-190)"
          # 앞 후보의 오탭으로 열린 화면이 남아 있을 뿐일 수 있다 — 복귀되면 계속 순회한다
          if return_to_rewards 2; then
            _fresh=$(analyze_screen || true); _fkind=$(scan_kind "$_fresh")
            case "$_fkind" in
              REWARD_MAIN|REWARD_SCROLL) ;;
              *) log INFO "리워드 복귀 실패 — 다음 사이클"; return 3 ;;
            esac
          else
            log INFO "리워드 복귀 실패 — 다음 사이클"
            if [ "${_ad_synced:-0}" = "0" ]; then
              local _bstreak
              _bstreak=$(cat "$STATE_DIR/blind_empty_streak" 2>/dev/null || echo 0)
              case "$_bstreak" in ''|*[!0-9]*) _bstreak=0 ;; esac
              _bstreak=$((_bstreak + 1))
              printf '%s' "$_bstreak" >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
              if [ "$_bstreak" -ge 3 ]; then
                printf '0' >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
                rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" 2>/dev/null || true
                local _cd; _cd=$(ad_fallback_cooldown)
                AD_PAUSED_UNTIL=$(( $(now_s) + _cd ))
                log WARN "블라인드 광고 탐색 ${_bstreak}연속 실패(today=${ADS_TODAY}) — 좌표 캐시 초기화·${_cd}초 쿨다운 후 재탐색"
                fb_send "AD_FEED_FALLBACK today=$ADS_TODAY/$DAILY_AD_MAX reason=stale_scan cooldown=${_cd}s"
                FALLBACK_CNT=$((FALLBACK_CNT + 1))
              fi
            fi
            return 3
          fi
          ;;
      esac
      # 1229a: 직전 후보가 검색 오탭이면 그 스크롤 구역 전체가 기억된다 — 같은 구역의 남은 후보는 누르지 않는다
      local _fban _fwbd
      _fban=$(scan_ban "$_fresh" 2>/dev/null || echo -1)
      _fwbd=$(wrong_slot_blocked_dys "$_fresh" "$_fban" 2>/dev/null || true)
      if [ -n "$_fwbd" ] && wrong_dy_blocked "$cy" "$_fban" "$_fwbd"; then
        log INFO "후보 y=$cy — 같은 스크롤 구역에서 검색 오탭으로 기억된 구역, 건너뜀"
        sk_zone=$((sk_zone + 1))
        continue
      fi
      _fbtns=$(printf '%s\n' "$_fresh" | sed -n 's/.*BTNS=\([^ ]*\).*/\1/p' | tr ',' '\n' | awk -v c="$cy" -v tol="$((H * 22 / 1000))" '$1+0>=c-tol && $1+0<=c+tol { print; exit }')
      if [ -z "$_fbtns" ]; then
        log INFO "후보 y=$cy 자리에 주황 버튼 미존재 — 다음 후보로"
        sk_btn=$((sk_btn + 1))
        continue
      fi
      cy="$_fbtns"
      tap $((W * 81 / 100)) "$cy"
      sleep 3
      local post_scan post_kind post_hash post_closec
      if is_search_screen; then
        wrong=$((wrong + 1))
        log WARN "광고 후보 y=$cy → 검색 화면(오탭) — 되돌아가 다음 후보 확인"
        local _bn _wban
        mark_bad_card_y "$cy"
        # 1227a: 검색 오탭은 bad_card_dy(진짜 광고 dy 683 과 겹침) 대신 '같은 스크롤 구역' 서명으로 오래 기억한다
        _wban=$(scan_ban "$_fresh" 2>/dev/null || echo -1)
        if [ "${_wban:-0}" -gt 0 ] 2>/dev/null; then
          mark_wrong_slot_sig "$_fresh" "$_wban" "$cy"
        else
          mark_wrong_slot_sig "$scan" "$ban" "$cy"
        fi
        _bn=$(grep -c . "$STATE_DIR/bad_card_y" 2>/dev/null || echo 0)
        fb_send "AD_BLIND_WRONG_SLOT y=$cy act=$(fg_act | cut -c1-60) bad=$_bn ttl=${BAD_WRONG_SLOT_SEC:-14400}s sig=$(ad_layout_dys "$_fresh" "$_wban" 2>/dev/null | cut -c1-60)"
        WRONG_SLOT_CNT=$((WRONG_SLOT_CNT + 1))
        local _prev_ay
        _prev_ay=$(cat "$STATE_DIR/ad_card_y" 2>/dev/null || true)
        near_y "$cy" "$_prev_ay" "$((H * 30 / 1000))" && rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" 2>/dev/null || true
        back; sleep 1.2; back; sleep 1.5
        local rscan rkind rhash
        rscan=$(analyze_screen || true)
        rkind=$(printf '%s\n' "$rscan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
        rhash=$(printf '%s\n' "$rscan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
        if [ "$rkind" = "REWARD_MAIN" ] && [ "$rhash" = "$fhash" ]; then
          # 같은 스크롤 상태로 돌아왔으면 후보 좌표가 유효 → 다음 후보 시도
          continue
        fi
        close_popups
        fb_send "AD_BLIND_NO_START cand=$cand_n wrong=$wrong sk_zone=$sk_zone sk_btn=$sk_btn sk_popup=$sk_popup sk_bad=$sk_bad"
        NO_START_CNT=$((NO_START_CNT + 1))
        return 3
      fi
      post_scan=$(analyze_screen || true)
      # KCP 본인인증 팝업(교환 센터 출금)은 광고 아님 — '나중에'로 닫고 이 자리는 다시 누르지 않는다
      if [ "$(scan_kcp "$post_scan")" = "1" ]; then
        log WARN "광고 후보 y=$cy 탭 직후 KCP 본인인증 팝업 → 나중에로 닫고 복귀"
        fb_send "KCP_MODAL_AFTER_TAP y=$cy"
        wrong=$((wrong + 1))
        _bad_this="${_bad_this:+$_bad_this }$cy"
        mark_bad_card_y "$cy"
        mark_bad_card_dy "$cy" "${_fban:-$ban}" "$_fresh"
        dismiss_kcp_modal || true
        recover_from_withdraw || true
        continue
      fi
      post_kind=$(printf '%s\n' "$post_scan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      post_hash=$(printf '%s\n' "$post_scan" | sed -n 's/.*HASH=\([^ ]*\).*/\1/p')
      post_closec=$(printf '%s\n' "$post_scan" | sed -n 's/.*CLOSE_C=\([0-9]*,[0-9]*\).*/\1/p')
      # 1229b: 팝업 뒤에 실제로 RewardAdActivity 가 떠 있으면(추가 리워드 팝업) 광고 시작으로 본다
      if [ "$post_kind" = "POPUP_MODAL" ] && ! is_ad_activity "$(fg_act)"; then
        log WARN "광고 후보 y=$cy 탭 직후 팝업 — 중앙 아래 × 로 닫고 다음 후보"
        sk_popup=$((sk_popup + 1))
        if [ -n "$post_closec" ]; then tap ${post_closec%,*} ${post_closec#*,}; else tap $((W * 50 / 100)) $((H * 69 / 100)); fi
        sleep 1.5
        continue
      fi
      if [ "$post_kind" = "REWARD_MAIN" ] && [ "$post_hash" = "$fhash" ]; then
        log WARN "광고 후보 y=$cy 탭 후 화면 변화 없음(미시작)"
        fb_send "AD_BLIND_NOT_STARTED y=$cy"
        continue
      fi
      # ── 진짜 광고 확정: RewardAdActivity (2026-12-16 실측) ─────────────────
      # 라이브(LivePlayActivity)·이벤트·영상 화면은 픽셀로는 광고처럼 보여도 광고가 아니다.
      # 여기서 확정되지 않으면 ADS_TODAY 를 절대 올리지 않는다(12-16 0/40 가짜 적립 대책).
      local _act
      if _act=$(ad_wait_start 7); then
        AD_CONFIRMED=1
        save_ad_card_pos "$cy" "$ban"
        log INFO "광고 액티비티 확인 y=$cy act=${_act##*/}"
        fb_send "AD_ACT_CONFIRMED y=$cy act=${_act##*/}"
        started=1; ad_y="$cy"
        break
      fi
      wrong=$((wrong + 1))
      local _bn2
      _bn2=$(grep -c . "$STATE_DIR/bad_card_y" 2>/dev/null || echo 0)
      fb_send "AD_BLIND_NOT_AD y=$cy act=${_act##*/} bad=$_bn2 ttl=${BAD_CARD_SEC:-3600}s"
      NOT_AD_CNT=$((NOT_AD_CNT + 1))
      _bad_this="${_bad_this:+$_bad_this }$cy"
      local _prev_ay2
      _prev_ay2=$(cat "$STATE_DIR/ad_card_y" 2>/dev/null || true)
      near_y "$cy" "$_prev_ay2" "$((H * 30 / 1000))" && rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" 2>/dev/null || true
      if is_live_activity "$_act"; then
        log WARN "광고 후보 y=$cy → 라이브 화면(광고 아님) — 수령 확인 후 다음 후보"
        mark_bad_card_y "$cy"
        mark_bad_card_dy "$cy" "${_fban:-$ban}" "$_fresh"
        printf '%s %s' "$cy" "$(now_s)" >"$STATE_DIR/live_card_y" 2>/dev/null || true
        live_try_claim || true
      else
        # 액티비티를 못 읽는 상태(dumpsys 실패)만 예전 픽셀 판정으로 폴백한다
        if [ -z "$_act" ]; then
          local post_adx post_adbar
          post_adx=$(printf '%s\n' "$post_scan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
          post_adbar=$(printf '%s\n' "$post_scan" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
          if { [ -n "$post_adx" ] || [ "$post_adbar" = "1" ] || [ "$post_kind" = "AD_OR_SUB" ]; }; then
            log WARN "광고 후보 y=$cy — 액티비티 판독 불가, 픽셀 판정으로 시작 처리"
            fb_send "AD_ACT_UNKNOWN y=$cy kind=$post_kind"
            started=1; ad_y="$cy"
            break
          fi
        fi
        # 스플래시는 두 가지다. 캔디병·이벤트 카드(카드 밖 CTA)는 그냥 이벤트 화면이고,
        # 미션 카드 안 버튼이 스플래시로 넘어가면 전면 광고가 로딩되는 경우가 있다(×·진행바 확인).
        local _spl=0
        case "$_act" in *SplashActivity*|*splash*) _spl=1 ;; esac
        if [ "$_spl" = "1" ] && y_in_cards "$cy" "$_cards_in"; then
          local _pi=0 _ps _pax _pbar _pa2 _pa2_spl
          while [ "$_pi" -lt 3 ]; do
            _pi=$((_pi + 1))
            sleep 2
            _pa2=$(fg_act)
            _pa2_spl=0
            case "$_pa2" in *SplashActivity*|*splash*) _pa2_spl=1 ;; esac
            _ps=$(analyze_screen || true)
            _pax=$(printf '%s\n' "$_ps" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
            _pbar=$(printf '%s\n' "$_ps" | sed -n 's/.*ADBAR=\([01]\).*/\1/p')
            if is_ad_activity "$_pa2" || { [ "$_pa2_spl" = "0" ] && ! is_live_activity "$_pa2" && { [ -n "$_pax" ] || [ "$_pbar" = "1" ]; }; }; then
              AD_CONFIRMED=1
              save_ad_card_pos "$cy" "$ban"
              log INFO "스플래시 뒤 광고 확인 y=$cy act=${_pa2##*/} ADX=${_pax:-none} ADBAR=${_pbar:-0}"
              fb_send "AD_ACT_CONFIRMED y=$cy act=${_pa2##*/} via=splash"
              started=1; ad_y="$cy"; _spl=2
              break
            fi
          done
          if [ "$_spl" = "2" ]; then break; fi
        fi
        log WARN "광고 후보 y=$cy → 광고 아님(${_act##*/}) — 리워드 복귀 후 다음 후보"
        # 광고가 아닌 자리는 기억해 다음 사이클부터 후순위로 민다(같은 자리 반복 탭 방지)
        mark_bad_card_y "$cy"
        mark_bad_card_dy "$cy" "${_fban:-$ban}" "$_fresh"
      fi
      # 되돌리기: 리워드 화면이 확인될 때까지(최대 2회) back·포인트 탭으로 복귀한다.
      # 12-16 실측: back 한 번 뒤 화면이 KIND=AD_OR_SUB(로딩)로 남으면 다음 후보가
      # AD_STALE_SCAN 으로 끊겨 사이클 전체가 끝났다 — 복귀를 확인해야 1508·842·349 를 계속 순회한다.
      if ! return_to_rewards 3; then
        log WARN "광고 아님 화면에서 리워드 복귀 실패 — 다음 사이클"
        fb_send "AD_RETURN_FAIL y=$cy act=${_act##*/}"
        RETURN_FAIL_CNT=$((RETURN_FAIL_CNT + 1))
        return 3
      fi
      continue
    done
    if [ "$started" -ne 1 ]; then
      log INFO "광고 후보 ${cand_n}개 모두 시작 확인 안 됨(오탭 ${wrong}) — 쿨다운"
      fb_send "AD_BLIND_NO_START cand=$cand_n wrong=$wrong sk_zone=$sk_zone sk_btn=$sk_btn sk_popup=$sk_popup sk_bad=$sk_bad"
      NO_START_CNT=$((NO_START_CNT + 1))
      pixel_reward_sweep || true
      AD_NO_CARD_STREAK=$(( ${AD_NO_CARD_STREAK:-0} + 1 ))
      if [ "${_ad_synced:-0}" = "0" ]; then
        local _bstreak="$AD_NO_CARD_STREAK"
        printf '%s' "$_bstreak" >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
        if [ "$_bstreak" -ge 3 ]; then
          AD_NO_CARD_STREAK=0
          printf '0' >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
          rm -f "$STATE_DIR/ad_card_y" "$STATE_DIR/ad_card_dy" 2>/dev/null || true
          local _cd; _cd=$(ad_fallback_cooldown)
          AD_PAUSED_UNTIL=$(( $(now_s) + _cd ))
          log WARN "블라인드 광고 후보 ${_bstreak}회 누적 미시작(today=${ADS_TODAY}, wrong=$wrong) — ${_cd}초 광고 쿨다운·피드 스와이프 전환"
          fb_send "AD_FEED_FALLBACK today=$ADS_TODAY/$DAILY_AD_MAX wrong=$wrong cooldown=${_cd}s"
          FALLBACK_CNT=$((FALLBACK_CNT + 1))
          back_to_feed; set_phase feed
          return 0
        fi
      fi
      back_to_feed; set_phase feed
      return 3
    fi
    AD_NO_CARD_STREAK=0
    printf '0' >"$STATE_DIR/blind_empty_streak" 2>/dev/null || true
    fb_send "AD_START n=$((ADS_TODAY + 1))/$DAILY_AD_MAX mode=blind y=$ad_y"
    AD_TRIES=$((AD_TRIES + 1))

    # 광고 시청 대기: 30초 광고 + 로딩. 42초부터 × 가 살아 있으면 닫기 단계로 넘긴다(최대 60초).
    # (예전에는 상태표시줄을 × 로 오판해 27초에 조기 이탈 → 광고가 아직 재생 중인데 닫기 시도 → 실패)
    local watched=3 fg="" wscan wkind wadx
    while [ "$watched" -lt 60 ]; do
      [ -f "$STOP_FILE" ] && return 1
      sleep 3; watched=$((watched + 3))
      fg=$(fg_pkg)
      if [ "$fg" != "$PKG" ]; then
        if is_ad_pkg "$fg" || is_launcher_pkg "$fg"; then
          BOUNCES=$((BOUNCES + 1))
          fb_send "AD_BOUNCE pkg=$fg where=ad_blind"
          ensure_tiktok || return 1
          sleep 2
          continue
        fi
        return 1
      fi
      # 광고 도중 액티비티가 라이브로 바뀌면 그건 광고가 아니다(카운트 금지)
      local _wa
      _wa=$(fg_act)
      if is_live_activity "$_wa"; then
        log WARN "광고 대기 중 라이브 화면 — 광고 아님으로 보고 중단"
        fb_send "AD_NOT_AD_LIVE today=$ADS_TODAY/$DAILY_AD_MAX"
        AD_CONFIRMED=0
        back; sleep 1.2; back; sleep 1.5
        return 3
      fi
      [ "$watched" -ge 42 ] || continue
      # 진짜 광고(RewardAdActivity)는 30초 시청 후 배지만 줄어들고 ×는 계속 있다(12-16 실측).
      # ADX 가 안 잡혀 60초까지 끌지 않도록 48초에서 닫기로 넘어간다.
      if [ "$watched" -ge 48 ] && [ "${AD_CONFIRMED:-0}" = "1" ]; then
        log INFO "광고 30초 시청 완료(${watched}초) — 닫기로"
        break
      fi
      wscan=$(analyze_screen || true)
      wkind=$(printf '%s\n' "$wscan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      wadx=$(printf '%s\n' "$wscan" | sed -n 's/.*ADX=\([0-9]*,[0-9]*\).*/\1/p')
      if [ "$wkind" = "REWARD_MAIN" ]; then
        log INFO "광고가 스스로 닫혀 리워드 복귀 (${watched}초)"
        break
      fi
      if [ -n "$wadx" ]; then break; fi
    done

    # 광고 닫기 (픽셀 전용 경로 — × → 추가 리워드 팝업 나중에 하기 → 리워드 복귀 확인)
    local retry=0 ad_closed=0 cscan ckind cclose cclosec
    if blind_ad_close; then ad_closed=1; fi

    if [ "$ad_closed" -ne 1 ]; then
      cscan=$(analyze_screen || true)
      ckind=$(printf '%s\n' "$cscan" | sed -n 's/.*KIND=\([A-Z_]*\).*/\1/p')
      [ "$ckind" = "REWARD_MAIN" ] && ad_closed=1
    fi

    if [ "$ad_closed" -ne 1 ]; then
      log WARN "광고 닫기/리워드 복귀 미확인 → 앱 재시작 (카운트 안 올림)"
      fb_send "AD_CLOSE_FAIL today=$ADS_TODAY/$DAILY_AD_MAX"
      fb_upload_live_screen "AD_CLOSE_FAIL today=$ADS_TODAY/$DAILY_AD_MAX" &
      # 같은 자리에서 연속 실패하면 앱이 '내일 다시 오세요' 팝업(일일 한도)을 띄운 상태나
      # 오늘 광고 재고가 바닥난 상태다. 3연속이면 오늘 광고는 끝난 것으로 처리해
      # 1분짜리 재시작 루프를 끊는다(AD_DONE 때 카운터 초기화).
      local cstreak
      cstreak=$(cat "$STATE_DIR/ad_fail_streak" 2>/dev/null || echo 0)
      case "$cstreak" in ''|*[!0-9]*) cstreak=0 ;; esac
      cstreak=$((cstreak + 1))
      printf '%s' "$cstreak" >"$STATE_DIR/ad_fail_streak" 2>/dev/null || true
      if [ "$cstreak" -ge 3 ]; then
        # 앱 카드가 아직 여유가 있으면(예: 앱 카운터가 따로 리셋됨) 오늘 광고를 끝내지 않는다
        if ui_refresh && ad_sync_from_app && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
          printf '0' >"$STATE_DIR/ad_fail_streak" 2>/dev/null || true
          log WARN "광고 ${cstreak}연속 실패지만 앱 카드가 ${ADS_TODAY}/${DAILY_AD_MAX} — 계속 시도"
          fb_send "AD_STREAK_KEEP today=$ADS_TODAY/$DAILY_AD_MAX fails=$cstreak"
          set_phase reward
          return 3
        fi
        ADS_TODAY="$DAILY_AD_MAX"; save_daily
        printf '0' >"$STATE_DIR/ad_fail_streak" 2>/dev/null || true
        log WARN "광고 닫기 ${cstreak}연속 실패 — 일일 한도/재고 소진으로 보고 오늘 광고 종료"
        fb_send "AD_DAILY_LIMIT_GUARD today=$ADS_TODAY/$DAILY_AD_MAX fails=$cstreak"
        set_phase reward
        return 0
      fi
      A shell am force-stop "$PKG" >/dev/null 2>&1 || true
      sleep 2
      launch_tiktok; sleep 4
      tap_rewards_tab; sleep 4
      return 4
    fi

    ADS_TODAY=$((ADS_TODAY + 1))
    save_daily
    printf '0' >"$STATE_DIR/ad_fail_streak" 2>/dev/null || true
    rm -f "$STATE_DIR/ad_fallback_streak" 2>/dev/null || true
    [ "${UI_OK:-0}" = "1" ] && { ad_sync_from_app || true; }
    log INFO "매일 광고 완료 (${ADS_TODAY}/${DAILY_AD_MAX})"
    fb_send "AD_DONE today=$ADS_TODAY/$DAILY_AD_MAX mode=blind confirmed=${AD_CONFIRMED:-0} act=$(fg_act | sed 's#.*/##')"
    blind_bsf_reset   # 0101a: 광고 완료 = 진행 회복이므로 BLIND_SCAN_FAIL 연속 횟수 초기화
    AD_OKS=$((AD_OKS + 1))
    fb_upload_live_screen "AD_DONE today=$ADS_TODAY/$DAILY_AD_MAX" &

    # 20분 타임혜택: 슬롯이 'O'(주황)이고 18% 이상일 때만 병행 수령
    local _now_r; _now_r=$(now_s)
    if [ -n "$rew_y" ] && [ "$rew_st" = "O" ] && [ "$rew_y" -ge $((H * 18 / 100)) ] 2>/dev/null && [ $((_now_r - ${LAST_BLIND_REW_TS:-0})) -ge "$REWARD_INTERVAL" ]; then
      # 글자 덤프가 되면 글자로, 안 되면 맨 위 주황 버튼 픽셀 스위프로 받는다
      if [ "${UI_OK:-0}" = "1" ]; then claim_time_benefit || true; else pixel_reward_sweep || true; fi
    fi
    set_phase reward
    return 3
  fi

  # 2) 광고 완료 후 20분 타임 혜택 (글자 우선, 실패/불가 시 픽셀 스위프 폴백)
  if [ -n "$rew_y" ] && [ "$rew_st" = "O" ] && [ "$rew_y" -ge $((H * 18 / 100)) ] 2>/dev/null; then
    if [ "${UI_OK:-0}" = "1" ]; then claim_time_benefit || pixel_reward_sweep || true; else pixel_reward_sweep || true; fi
  elif [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ] && [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ] && [ $(( $(now_s) - ${LAST_BLIND_REW_TS:-0} )) -ge "$REWARD_INTERVAL" ]; then
    if [ "${UI_OK:-0}" = "1" ]; then claim_time_benefit || pixel_reward_sweep || true; else pixel_reward_sweep || true; fi
  fi
  return 0
}

# 리워드 수령: 0=처리함 1=아직(재시도) 2=화면 진입 실패
reward_flow() {
  load_daily
  CYCLES=$((CYCLES + 1))
  set_phase reward
  log INFO "── 사이클 $CYCLES · 리워드 수령 시작 (오늘 ${REWARDS_TODAY}/${DAILY_REWARD_MAX}회, 출석=${CHECKIN_DONE})"
  fb_send "CYCLE_START n=$CYCLES swipes=$SWIPES today=$REWARDS_TODAY/$DAILY_REWARD_MAX checkin=$CHECKIN_DONE"
  ensure_screen || return 2
  ensure_tiktok || { log WARN "틱톡을 앞으로 못 가져옴"; fb_send "REWARD_SKIP:NO_TIKTOK"; return 2; }
  ui_refresh_opt >/dev/null 2>&1 || true
  if is_comment_screen; then
    log WARN "댓글창 열림 감지 → 뒤로가기로 닫고 진행"
    fb_send "CLOSE_COMMENT_SHEET where=reward_start"
    back; sleep 1.2
  fi
  local _bscan=""
  _bscan=$(analyze_screen || true)
  if kcp_guard "$_bscan"; then _bscan="$KCP_LAST_SCAN"; fi
  case "$_bscan" in
    *KIND=REWARD_MAIN*|*KIND=REWARD_SCROLL*)
      DUMP_FAIL_STREAK=0; NOT_ON_REWARDS_STREAK=0
      reward_blind_flow; return $?
      ;;
  esac
  tap_rewards_tab; sleep 4
  _bscan=$(analyze_screen || true)
  if kcp_guard "$_bscan"; then _bscan="$KCP_LAST_SCAN"; fi
  case "$_bscan" in
    *KIND=REWARD_MAIN*|*KIND=REWARD_SCROLL*|*KIND=POPUP_MODAL*)
      DUMP_FAIL_STREAK=0; NOT_ON_REWARDS_STREAK=0
      reward_blind_flow; return $?
      ;;
  esac
  close_popups
  [ -n "${UI_RAW:-}" ] || ui_refresh || true
  local _feed_diag="ok=${UI_OK:-0}:len=${#UI_RAW}:nt=$(printf '%s' "$UI_TABLE" | head -n 2 | cut -f2 | tr '\n' ',' | cut -c1-35)"
  if ! on_rewards && is_blind_rewards_screen; then
    DUMP_FAIL_STREAK=0
    NOT_ON_REWARDS_STREAK=0
    reward_blind_flow
    return $?
  fi
  if ! on_rewards; then
    tap_rewards_tab; sleep 4; close_popups
    ui_refresh || { sleep 2; ui_refresh || true; }
    if ! on_rewards && is_blind_rewards_screen; then
      DUMP_FAIL_STREAK=0; NOT_ON_REWARDS_STREAK=0
      reward_blind_flow; return $?
    fi
  fi
  if ! on_rewards; then
    if ui_has_any "시청하고" "자세히 알아보기" "지금 설치하기" "지금 쇼핑하기" "지금 체험하기"; then
      log WARN "피드 스폰서 광고 위 — 스와이프 후 포인트 탭 재진입"
      swipe_up; sleep 1.5
    fi
    back; sleep 1
    tap $((W * 10 / 100)) $((H * 92 / 100)); sleep 2
    ui_refresh || true
    tap_rewards_tab; sleep 4; close_popups
    ui_refresh || { sleep 2; ui_refresh || true; }
    if ! on_rewards && is_blind_rewards_screen; then
      DUMP_FAIL_STREAK=0; NOT_ON_REWARDS_STREAK=0
      reward_blind_flow; return $?
    fi
  fi
  if ! on_rewards; then
    recover_wrong_screen
    ui_refresh || true
  fi
  # 검색 화면에 남아 있으면 back으로 빠져나와 포인트 탭 재진입
  if ! on_rewards && is_search_screen; then
    log WARN "검색 화면에 있음 → 뒤로가기로 복귀"
    fb_send "RECOVER_FROM_SEARCH where=reward_flow"
    back; sleep 1.2; back; sleep 1.5
    tap_rewards_tab; sleep 3
    close_popups
    ui_refresh || true
  fi
  if ! on_rewards; then
    if is_blind_rewards_screen; then
      DUMP_FAIL_STREAK=0
      NOT_ON_REWARDS_STREAK=0
      reward_blind_flow
      return $?
    fi
    local _bscan=""
    _bscan=$(analyze_screen || true)
    case "$_bscan" in
      *KIND=REWARD_MAIN*|*KIND=REWARD_SCROLL*|*KIND=POPUP_MODAL*)
        DUMP_FAIL_STREAK=0; NOT_ON_REWARDS_STREAK=0
        reward_blind_flow
        return $?
        ;;
    esac
    if [ "$UI_OK" != "1" ]; then
      DUMP_FAIL_STREAK=$(( ${DUMP_FAIL_STREAK:-0} + 1 ))
      log WARN "화면을 읽지 못함(uiautomator dump 실패 streak=$DUMP_FAIL_STREAK) — ${REWARD_RETRY}초 뒤 다시"
      fb_send "REWARD_SKIP:DUMP_FAIL streak=$DUMP_FAIL_STREAK"
      if [ "$DUMP_FAIL_STREAK" -eq 1 ]; then
        local _foc _act
        _foc=$(ash "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp' | head -n 2 | tr '\n\r\t' '   '" 2>/dev/null | cut -c1-90)
        _act=$(ash "dumpsys activity activities 2>/dev/null | grep -E 'mResumedActivity|topResumedActivity' | head -n 2 | tr '\n\r\t' '   '" 2>/dev/null | cut -c1-120)
        fb_send "DUMP_DIAG ${LAST_DUMP_DIAG:-none} feed=${_feed_diag:-none} foc=${_foc:-none} act=${_act:-none}"
      fi
      if [ "$DUMP_FAIL_STREAK" -ge 2 ]; then
        DUMP_FAIL_STREAK=0
        log WARN "DUMP_FAIL 연속 2회 — 틱톡 재시작"
        fb_send "FORCE_RESTART reason=DUMP_FAIL"
        ash "am force-stop $PKG" >/dev/null 2>&1
        sleep 2
        ensure_tiktok || true
        sleep 3
      elif [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ]; then
        back_to_feed
      fi
      set_phase feed
      return 1
    fi
    DUMP_FAIL_STREAK=0
    local rfg; rfg=$(fg_pkg)
    if user_using_other_app; then
      log INFO "리워드 진행 중 사용자 앱($rfg) 전환 → 즉시 중단"
      set_phase feed
      return 2
    fi
    if is_ad_pkg "$rfg"; then
      log WARN "리워드 진입 중 외부광고($rfg) 이탈 → 강제종료 후 복구"
      fb_send "AD_BOUNCE pkg=$rfg where=reward"
      ash "am force-stop $rfg" >/dev/null 2>&1 || true
      ash "am force-stop $PKG" >/dev/null 2>&1 || true
      sleep 2
      ensure_tiktok || true
      sleep 3
      set_phase feed
      return 4
    fi
    if ui_has_any "TikTok 라이브" "님이 참여함" "크리에이터가 만 18세"; then
      if live_try_claim; then
        back; sleep 1.2
        NOT_ON_REWARDS_STREAK=0
        [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ] && back_to_feed
        return 2
      fi
    fi
    NOT_ON_REWARDS_STREAK=$(( ${NOT_ON_REWARDS_STREAK:-0} + 1 ))
    log WARN "리워드 화면 아님(streak=$NOT_ON_REWARDS_STREAK) → $(ui_texts)"
    fb_send "REWARD_SKIP:NOT_ON_REWARDS streak=$NOT_ON_REWARDS_STREAK t=$(ui_texts)"
    if [ "$NOT_ON_REWARDS_STREAK" -ge 2 ]; then
      NOT_ON_REWARDS_STREAK=0
      log WARN "NOT_ON_REWARDS 연속 2회 — 틱톡 재시작"
      fb_send "FORCE_RESTART reason=NOT_ON_REWARDS"
      ash "am force-stop $PKG" >/dev/null 2>&1
      sleep 2
      ensure_tiktok || true
      sleep 3
      set_phase feed
      return 1
    fi
    if ui_has_any "시청하고" "광고"; then
      swipe_up; sleep 1.2
    fi
    [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ] && back_to_feed
    return 2
  fi
  DUMP_FAIL_STREAK=0
  NOT_ON_REWARDS_STREAK=0

  # 글자 기반 미션 한 바퀴 (출석·내일 예약·20분 혜택·검색 6회·시간당 추가 보상)
  rewards_text_pass || true
  # 리워드 페이지는 uiautomator idle 오류로 글자 덤프가 자주 막힌다 → 맨 위 레이아웃에서 주황 버튼 픽셀 스위프
  if [ "${UI_OK:-0}" != "1" ]; then pixel_reward_sweep || true; fi
  if ui_has "120/120분" sub || ui_has "6/6" sub || ui_has "10/10" sub || ui_has_any "오늘 리워드 완료" "오늘의 리워드 완료" || { ui_has "120분 시청" sub && ui_has "750 받" sub; }; then
    if [ "$REWARDS_TODAY" -lt "$DAILY_REWARD_MAX" ]; then
      REWARDS_TODAY="$DAILY_REWARD_MAX"
      save_daily
      log INFO "오늘 20분 리워드 ${DAILY_REWARD_MAX}회 완료 감지"
      fb_send "REWARD_DAILY_FULL today=$REWARDS_TODAY/$DAILY_REWARD_MAX"
    fi
  fi

  if [ "$DAILY_REWARD_MAX" -gt 0 ] && [ "$REWARDS_TODAY" -ge "$DAILY_REWARD_MAX" ]; then
    log INFO "오늘 20분 리워드 ${REWARDS_TODAY}/${DAILY_REWARD_MAX}회 이미 완료"
    # 영상 120분 완료 뒤에도 타임 혜택 '받기' 버튼이 남아 있으면 먼저 챙김
    claim_time_benefit || true
    bonus_ad_flow || true
    if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
      local ad_rc=0
      daily_ads $((DAILY_AD_MAX - ADS_TODAY)); ad_rc=$?
      back_to_feed
      set_phase feed
      [ "$ad_rc" -eq 2 ] && return 3
      [ "$ad_rc" -ne 0 ] && return 1
      return 0
    fi
    back_to_feed
    set_phase feed
    return 0
  fi

  local ad_target="$AD_PER_CYCLE"
  [ "$AD_PRIORITY" = "1" ] && ad_target=$((DAILY_AD_MAX - ADS_TODAY))

  local rc
  if [ "${TEXT_PASS_CLAIMED:-0}" = "1" ]; then
    rc=0
  else
    find_tap_reward_button; rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    sleep 1
    close_popups
    REWARDS=$((REWARDS + 1))
    reward_sync_from_app || REWARDS_TODAY=$((REWARDS_TODAY + 1))
    save_daily
    log INFO "포인트 받기 완료 (누적 $REWARDS회 · 오늘 ${REWARDS_TODAY}/${DAILY_REWARD_MAX}회)"
    fb_send "REWARD_OK n=$REWARDS today=$REWARDS_TODAY/$DAILY_REWARD_MAX t=$(ui_sig)"
    if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ] && [ "$AD_PRIORITY" = "1" ]; then
      local ad_rc=0
      daily_ads "$ad_target"; ad_rc=$?
      if [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
        back_to_feed; set_phase feed
        [ "$ad_rc" -eq 2 ] && return 3
        return 1
      fi
    fi
    back_to_feed
    set_phase feed
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    log INFO "포인트 받기 버튼이 아직 없음(쿨다운) — ${REWARD_RETRY}초 뒤 다시"
    fb_send "REWARD_WAIT t=$(ui_sig)"
    if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ] && [ "$AD_PRIORITY" = "1" ]; then
      local ad_rc=0
      daily_ads "$ad_target"; ad_rc=$?
      if [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ]; then
        back_to_feed; set_phase feed
        [ "$ad_rc" -eq 2 ] && return 3
        return 1
      fi
    fi
    back_to_feed
    set_phase feed
    return 1
  fi
  log WARN "포인트 받기 버튼을 못 찾음 → $(ui_texts)"
  fb_send "REWARD_MISS btn=none t=$(ui_texts)"
  if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ] && [ "$AD_PRIORITY" = "1" ]; then
    local ad_rc=0
    daily_ads "$ad_target"; ad_rc=$?
    back_to_feed; set_phase feed
    [ "$ad_rc" -eq 2 ] && return 3
    return 1
  fi
  back_to_feed
  set_phase feed
  return 1
}

# ---------------------------------------------------------------- 스와이프
do_swipe() {
  local x1 x2 y1 y2 dur dx
  x1=$((W * 42 / 100 + RANDOM % (W * 14 / 100)))   # 0.42~0.56
  dx=$((RANDOM % 21 - 10))
  x2=$((x1 + dx))
  y1=$((H * 72 / 100 + RANDOM % (H * 8 / 100)))    # 0.72~0.80
  y2=$((H * 20 / 100 + RANDOM % (H * 8 / 100)))    # 0.20~0.28
  dur=$((240 + RANDOM % 181))                       # 240~420ms
  swipe "$x1" "$y1" "$x2" "$y2" "$dur"
  dbg "swipe $x1,$y1 → $x2,$y2 (${dur}ms)"
}

hard_swipe() {
  swipe $((W * 48 / 100)) $((H * 82 / 100)) $((W * 48 / 100)) $((H * 18 / 100)) 420
}

guard_screen() { # 스와이프 사이 화면 점검
  if ! ui_refresh; then
    local act _gsc
    act=$(fg_act)
    # KCP 본인인증 팝업(교환 센터 출금)이면 '나중에'로 닫고 복귀 — '계속' 금지
    _gsc=$(analyze_screen || true)
    if [ "$(scan_kcp "$_gsc")" = "1" ]; then
      log WARN "KCP 본인인증 팝업 감지 → 나중에로 닫고 복귀"
      fb_send "KCP_MODAL_IN_GUARD"
      dismiss_kcp_modal || true
      recover_from_withdraw || true
      return 0
    fi
    case "$act" in
      *Ad*|*ad*|*WebView*|*Landing*|*Reward*|*Interstitial*|*Popup*|*Browser*|*Spark*|*Bullet*|*Lynx*)
        log WARN "광고/웹뷰 화면 감지($act) → 상단 X·뒤로가기"
        tap $((W * 93 / 100)) $((H * 6 / 100)); sleep 1
        tap $((W * 91 / 100)) $((H * 8 / 100)); sleep 1
        back; sleep 1
        ;;
      "$PKG"/*MainActivity*) : ;;
      "$PKG"/*)
        [ -n "$act" ] && {
          log WARN "서브 화면(DUMP_FAIL: $act) → 뒤로가기"
          back; sleep 1
        }
        ;;
    esac
    return 0
  fi
  if ui_has_any "광고 시청" "획득하기" "추가 리워드" "나중에 하기" "나중에" "축하합니다" "출석체크" "건너뛰기" "Skip" "닫기" "Close" \
     || printf '%s' "${UI_RAW:-}" | grep -qiE 'resource-id="[^"]*(ad_close|close_btn|btn_close|iv_close|skip_btn)'; then
    log WARN "피드 위 팝업/광고 감지 → 닫기"
    close_popups
    # 팝업을 닫은 화면이 교환 센터(withdraw)면 바로 빠져나간다
    if [ "${UI_OK:-0}" = "1" ] && ui_refresh && [ "$(wrong_screen_kind)" = "withdraw" ]; then
      log WARN "교환 센터(withdraw) 화면 → 복귀"
      fb_send "GUARD kind=withdraw"
      recover_wrong_screen
      back_to_feed
    fi
    return 0
  fi
  local kind
  kind=$(wrong_screen_kind)
  if [ -n "$kind" ]; then
    log WARN "화면 이탈($kind) → 피드 복귀"
    fb_send "GUARD kind=$kind"
    recover_wrong_screen
    back_to_feed
    return 0
  fi
  # 리워드/혜택 화면에 들어와 있으면 피드로 돌린다
  if on_rewards; then
    dbg "가드: 리워드 화면 → 피드로"
    back_to_feed
  fi
  return 0
}

sync_pickle_usage() {
  local now pct used body obs state
  now=$(now_s)
  [ $(( now - ${LAST_USAGE_SYNC:-0} )) -lt 300 ] && return 0
  ui_refresh || return 0
  pct=$(printf '%s\n' "$UI_TABLE" | $AWK -F'\t' '
    {
      s = $2 " " $3
      if (s ~ /사용량|남은|크레딧|무료|리셋|플랜/ || s ~ /^[[:space:]]*[0-9]{1,3}%[[:space:]]*$/) {
        if (match(s, /[0-9]{1,3}%/)) {
          v = substr(s, RSTART, RLENGTH-1) + 0
          if (v >= 0 && v <= 100) { print v; exit }
        }
      }
    }')
  [ -n "$pct" ] || return 0
  LAST_USAGE_SYNC="$now"
  used=$((100 - pct))
  [ -z "$FB_TOKEN" ] && { fb_login || return 0; }
  # V3 사용량 원장(2026-12-19) — observed_at(ISO-8601 UTC) · ttl_sec · state.
  # UNKNOWN(미측정)은 여기서 쓰지 않는다: pct 를 못 읽으면 위에서 return 0.
  obs=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  state="OK"; [ "$pct" -le 0 ] && state="EXHAUSTED"
  body="{\"remaining_pct\":$pct,\"used_pct\":$used,\"updatedAt\":$(now_ms),\"observed_at\":\"$obs\",\"ttl_sec\":3600,\"state\":\"$state\"}"
  curl -s --connect-timeout 3 --max-time 6 -o /dev/null -X PATCH "$FB_DB/usage/gyeouri.json?auth=$FB_TOKEN" \
    -H 'Content-Type: application/json' -d "$body" 2>/dev/null || true
  log INFO "비서실 사용량 동기화: 남은 ${pct}% (사용 ${used}%) · observed_at ${obs} · ${state}"
}

# ---------------------------------------------------------------- 사용자 개입
ime_open() { # 현재 입력창(키보드)이 실제로 화면에 떠 있는지 (mIsInputViewShown=true 오탐 제외)
  local v
  v=$(ash "dumpsys input_method 2>/dev/null | grep -E 'mInputShown=' | head -n 1" 2>/dev/null || true)
  case "$v" in *"mInputShown=true"*) return 0 ;; esac
  return 1
}

pause_for_user() { # pause_for_user "패키지"
  local why="$1" waited=0 fg idle_s=0 off_s=0 ws
  PAUSES=$((PAUSES + 1))
  set_phase paused
  log WARN "다른 앱 사용 중($why) — 일시 정지. 틱톡으로 돌아오면 자동 재개"
  fb_send "PAUSE user_app=$why swipes=$SWIPES"
  case "$why" in *pickle*|*pepper*) sync_pickle_usage ;; esac
  : >"$PAUSE_FILE" 2>/dev/null
  while :; do
    [ -f "$STOP_FILE" ] && { rm -f "$PAUSE_FILE"; return 1; }
    sleep 2; waited=$((waited + 2))
    fg=$(fg_pkg)
    if [ "$fg" = "$PKG" ]; then
      rm -f "$PAUSE_FILE" 2>/dev/null
      log INFO "틱톡 복귀 확인 — 재개 (대기 ${waited}초)"
      fb_send "RESUME after=${waited}s"
      set_phase feed
      return 0
    fi
    if is_launcher_pkg "$fg"; then
      log INFO "홈 화면($fg) 이동 감지 — 틱톡 자동 재개 (대기 ${waited}초)"
      fb_send "AUTO_RESUME_HOME pkg=$fg after=${waited}s"
      rm -f "$PAUSE_FILE" 2>/dev/null
      ALLOW_LAUNCH=1 launch_tiktok || true
      sleep 2
      set_phase feed
      return 0
    fi
    case "$fg" in
      *pickle*|*pepper*)
        if ime_open; then
          idle_s=0
        else
          idle_s=$((idle_s + 2))
          if [ "${PICKLE_IDLE_RESUME:-0}" -gt 0 ] && [ "$idle_s" -ge "${PICKLE_IDLE_RESUME:-0}" ]; then
            log INFO "피클 앱 ${idle_s}초 무반응(키보드 닫힘) → 틱톡 자동 전환"
            fb_send "AUTO_RESUME_IDLE pkg=$fg idle=${idle_s}s"
            rm -f "$PAUSE_FILE" 2>/dev/null
            ALLOW_LAUNCH=1 launch_tiktok || true
            sleep 2
            set_phase feed
            return 0
          fi
        fi
        ;;
      *) idle_s=0 ;;
    esac
    if [ $((waited % 10)) -eq 0 ]; then
      ws=$(wake_state)
      case "$ws" in
        Asleep|Dozing)
          off_s=$((off_s + 10))
          if [ "$off_s" -ge 30 ]; then
            log INFO "화면 꺼짐(${ws} ${off_s}초) 확인 — 틱톡 자동 재개 (fg=${fg:-?} 대기 ${waited}초)"
            fb_send "AUTO_RESUME_SCREEN_OFF pkg=${fg:-?} ws=$ws off=${off_s}s after=${waited}s"
            rm -f "$PAUSE_FILE" 2>/dev/null
            ensure_screen || true
            ALLOW_LAUNCH=1 launch_tiktok || true
            sleep 2
            set_phase feed
            return 0
          fi
          ;;
        *) off_s=0 ;;
      esac
    fi
    if [ $((waited % 300)) -eq 0 ]; then
      log INFO "일시 정지 중 (${waited}초) fg=${fg:-?} ws=${ws:-?}"
      fb_send "PAUSE_HOLD ${waited}s fg=${fg:-?} ws=${ws:-?}"
      case "$fg" in *pickle*|*pepper*) sync_pickle_usage ;; esac
      save_state
    fi
    if [ "$RUN_MINUTES" != "0" ] && [ -n "$RUN_MINUTES" ]; then
      local elapsed=$(( $(now_s) - START_TS ))
      [ "$elapsed" -ge $((RUN_MINUTES * 60)) ] && { log INFO "실행 시간 종료"; return 1; }
    fi
  done
}

is_launcher_pkg() {
  case "$1" in
    com.sec.android.app.launcher|com.google.android.apps.nexuslauncher|com.android.launcher*|com.miui.home|com.oppo.launcher|com.huawei.android.launcher) return 0 ;;
  esac
  return 1
}

handle_away() { # 틱톡이 앞에 없을 때
  local fg="$1" fg2
  BOUNCES=$((BOUNCES + 1))
  case "$fg" in
    ""|unknown|com.android.systemui)
      ensure_screen || return 0
      fg2=$(fg_pkg)
      if [ "$fg2" = "$PKG" ]; then return 0; fi
      if is_launcher_pkg "$fg2" || [ "$fg2" = "com.android.systemui" ] || [ -z "$fg2" ]; then
        log INFO "잠금/시스템 화면 → 틱톡 라이트 실행"
        fb_send "AUTO_LAUNCH pkg=${fg2:-none}"
        ensure_tiktok || log WARN "실행 실패"
        sleep 1
        return 0
      fi
      fg="$fg2"
      ;;
  esac
  if is_ad_pkg "$fg"; then
    log WARN "외부앱($fg) → 틱톡 앞으로 복귀"
    fb_send "AD_BOUNCE pkg=$fg"
    ensure_tiktok || log WARN "복귀 실패"
    sleep 1
    return 0
  fi
  if is_macro_idle_pkg "$fg" && ! ime_open; then
    MACRO_BOUNCE_STREAK=$(( ${MACRO_BOUNCE_STREAK:-0} + 1 ))
    if [ "$MACRO_BOUNCE_STREAK" -le 5 ]; then
      log INFO "자동화 앱($fg) 전면 유지(키보드 닫힘) → 강제종료 없이 틱톡 복귀 (${MACRO_BOUNCE_STREAK}/5)"
      fb_send "AUTO_BOUNCE pkg=$fg n=$MACRO_BOUNCE_STREAK"
      if ensure_tiktok; then
        MACRO_BOUNCE_STREAK=0
      else
        log WARN "복귀 실패 (${MACRO_BOUNCE_STREAK}/5)"
      fi
      sleep 1
      return 0
    fi
    log WARN "자동화 앱($fg) 복귀 5연속 실패 — 루프 중단 후 대기 전환"
    fb_send "AUTO_BOUNCE_GIVEUP pkg=$fg n=$MACRO_BOUNCE_STREAK"
    MACRO_BOUNCE_STREAK=0
    pause_for_user "$fg"
    return 0
  fi
  if is_launcher_pkg "$fg"; then
    log INFO "홈 화면($fg) 유지 → 틱톡 라이트 자동 실행"
    fb_send "AUTO_LAUNCH pkg=$fg"
    ensure_tiktok || log WARN "자동 실행 실패"
    sleep 1
    return 0
  fi
  pause_for_user "$fg"
}

# ---------------------------------------------------------------- 메인 루프
run_loop() {
  local next_reward now fg guard_counter=0 fb_counter=0 last_hb stuck_sig="" stuck=0
  next_reward=$(now_s)
  last_hb=$(now_s)
  set_phase feed
  log INFO "자동화 시작 — ${W}x${H}, 편당 ${SWIPE_WAIT}초, 리워드 ${REWARD_INTERVAL}초"
  fb_send "START dev=${DEV_MODEL:-?} ${W}x${H} wait=${SWIPE_WAIT}s reward=${REWARD_INTERVAL}s ad=${AD_MODE} build=0101a"
  if [ "${FORCE_LAUNCH:-0}" = "1" ]; then
    ensure_screen || true
    ensure_tiktok || true
    sleep 2
  fi

  while :; do
    local t_cycle t_done wait_left
    t_cycle=$(now_s)
    [ -f "$STOP_FILE" ] && { log INFO "중지 신호"; return 0; }
    if [ "$MAX_SWIPES" != "0" ] && [ "$SWIPES" -ge "$MAX_SWIPES" ]; then
      log INFO "${MAX_SWIPES}편 완료 — 종료"; return 0
    fi
    if [ -n "$RUN_MINUTES" ] && [ "$RUN_MINUTES" != "0" ]; then
      [ $(( $(now_s) - START_TS )) -ge $((RUN_MINUTES * 60)) ] && { log INFO "실행 시간 종료"; return 0; }
    fi

    load_daily
    if [ "${MIDNIGHT_APP_RESET:-0}" = "1" ]; then
      local mfg; mfg=$(fg_pkg)
      if [ "$mfg" = "$PKG" ] || is_launcher_pkg "$mfg" || [ -z "$mfg" ]; then
        MIDNIGHT_APP_RESET=0
        log INFO "자정 경과 — 틱톡 앱 완전 종료 후 재실행"
        fb_send "MIDNIGHT_FORCE_RESTART date=$DAILY_DATE"
        ash "am force-stop $PKG" >/dev/null 2>&1 || true
        sleep 2
        launch_tiktok || true
        sleep 4
        next_reward=$(now_s)
        set_phase feed
        continue
      fi
    fi
    if [ "${DAILY_PROBE:-0}" = "1" ]; then
      DAILY_PROBE=0
      reward_flow
      continue
    fi
    if [ "$DAILY_REWARD_MAX" -gt 0 ] && [ "$REWARDS_TODAY" -ge "$DAILY_REWARD_MAX" ] \
       && { [ "$DAILY_CHECKIN" != "1" ] || [ "$CHECKIN_DONE" = "1" ]; } \
       && { [ "$AD_MODE" = "off" ] || [ "$ADS_TODAY" -ge "$DAILY_AD_MAX" ]; }; then
      log INFO "오늘 목표 완료 (리워드 ${REWARDS_TODAY}/${DAILY_REWARD_MAX}회, 광고 ${ADS_TODAY}/${DAILY_AD_MAX}회, 출석=${CHECKIN_DONE})"
      fb_send "DAILY_DONE rewards=$REWARDS_TODAY/$DAILY_REWARD_MAX ads=$ADS_TODAY/$DAILY_AD_MAX checkin=$CHECKIN_DONE"
      if [ "$DAILY_DONE_STOP" = "1" ]; then
        return 0
      fi
      local done_date="$DAILY_DATE" idle_t=0
      set_phase daily_wait
      stay_awake_off
      [ "$(fg_pkg)" = "$PKG" ] && raw_key KEYCODE_HOME
      while [ "$(date '+%Y%m%d')" = "$done_date" ]; do
        [ -f "$STOP_FILE" ] && { log INFO "중지 신호"; return 0; }
        idle_t=$((idle_t + 1))
        # 10분마다 앱 카드 수치를 다시 읽어 새로 생긴 리워드(시간당 추가 보상·카운터 리셋)를 챙긴다.
        # 단, 사용자가 다른 앱을 쓰고 있으면 건드리지 않는다.
        if [ "${IDLE_COLLECT:-1}" = "1" ] && [ "$idle_t" -ge 20 ]; then
          idle_t=0
          local ifg
          ifg=$(fg_pkg)
          if [ "$ifg" = "$PKG" ] || is_launcher_pkg "$ifg" || [ -z "$ifg" ]; then
            log INFO "대기 중 재확인 — 앱 카드 수치 동기화"
            fb_send "IDLE_PROBE"
            stay_awake_on
            DAILY_PROBE=1
            set_phase feed
            break
          fi
        fi
        sleep 30
      done
      if [ "${DAILY_PROBE:-0}" = "1" ]; then
        next_reward=$(now_s)
        continue
      fi
      load_daily
      stay_awake_on
      next_reward=$(now_s)
      set_phase feed
      log INFO "새 날짜($DAILY_DATE) 시작 — 자동화 재개"
      fb_send "DAILY_RESUME date=$DAILY_DATE"
      continue
    fi

    ensure_screen || return 1
    fg=$(fg_pkg)
    if [ "$fg" != "$PKG" ]; then
      handle_away "${fg:-unknown}"
      [ -f "$STOP_FILE" ] && return 0
      continue
    fi
    MACRO_BOUNCE_STREAK=0
    # 사용자가 틱톡에서 키보드로 입력 중(댓글·검색)이면 화면을 건드리지 않고 기다린다
    # (2026-12-12 05:03 "내가 컨트롤하거나 채팅창에 글을 쓰고 있을 때는 멈추고").
    if ime_open; then
      IME_HOLD=$(( ${IME_HOLD:-0} + 1 ))
      [ "$IME_HOLD" -eq 1 ] && { log INFO "사용자 입력 중(키보드 열림) — 화면 건드리지 않고 대기"; fb_send "PAUSE ime_open"; }
      # 댓글창을 열어 둔 채 자리를 비우면 자동화가 영영 멈춘다 → 5분 넘게 입력창이 열려 있으면
      # 키보드만 닫고 이어간다(영상이 재생 중이면 화면 해시가 계속 바뀌어 '무변화' 판정은 못 쓴다).
      if [ "$IME_HOLD" -ge 50 ]; then
        log INFO "입력창이 5분째 열려 있음 — 키보드/댓글창 닫고 자동화 재개"
        fb_send "IME_IDLE_CLOSE"
        back; sleep 1.5
        if ui_refresh >/dev/null 2>&1 && is_comment_screen; then
          back; sleep 1.2
        fi
        IME_HOLD=0
      fi
      nap 6
      continue
    fi
    # 키보드가 열렸다 닫혔다 흔들리면 IME_HOLD 가 0 으로 리셋돼 댓글창에 영원히 멈춘다(12-16 실측).
    # 닫힌 동안은 2씩 줄여 30초쯤 지나면 "입력 끝"으로 보고, 그 전에는 화면을 건드리지 않는다.
    if [ "${IME_HOLD:-0}" -gt 0 ]; then
      IME_HOLD=$(( IME_HOLD - 2 ))
      if [ "$IME_HOLD" -le 0 ]; then
        IME_HOLD=0
        log INFO "입력 끝 — 자동화 재개"
        fb_send "RESUME after=ime"
      fi
    fi

    # 매일 1회 피드 영상 좋아요 7P 미션 (MainActivity가 아니면 back_to_feed로 피드 복귀 후 1회 실행)
    if [ "$LIKE_DONE" = "0" ] && [ "$(fg_pkg)" = "$PKG" ] && ! user_using_other_app; then
      local _act_lk _sc_lk; _act_lk=$(fg_act || true)
      _sc_lk=$(analyze_screen || true)
      if scan_is_reward_page "$_sc_lk"; then
        back_to_feed >/dev/null 2>&1 || true
        sleep 1
        _act_lk=$(fg_act || true)
        _sc_lk=$(analyze_screen || true)
      else
        case "$_act_lk" in
          *MainActivity*|*SplashActivity*) : ;;
          *)
            back_to_feed >/dev/null 2>&1 || true
            sleep 1
            _act_lk=$(fg_act || true)
            _sc_lk=$(analyze_screen || true)
            ;;
        esac
      fi
      case "$_act_lk" in
        *MainActivity*|*SplashActivity*)
          if ! scan_is_reward_page "$_sc_lk"; then
            do_swipe; SWIPES=$((SWIPES + 1)); sleep 1.5
            if ! user_using_other_app && [ "$(fg_pkg)" = "$PKG" ]; then
              tap $((W / 2)) $((H * 45 / 100))
              sleep 0.12
              tap $((W / 2)) $((H * 45 / 100))
              LIKE_DONE=1; save_daily
              log INFO "일일 좋아요 7P 미션 완료 (피드 더블탭)"
              fb_send "LIKE_DONE today=1 method=double_tap"
              sleep 1
            fi
          fi
          ;;
      esac
    fi

    now=$(now_s)
    if [ "$now" -ge "$next_reward" ]; then
      local _rf0 rrc
      _rf0=$(now_s)
      reward_flow
      rrc=$?
      # 1229b: 주기 소요 시간(리워드·광고 처리 구간)을 경량 기록 → STATS last_cycle/avg_cycle
      LAST_CYCLE_SEC=$(( $(now_s) - _rf0 ))
      CYCLE_FLOW_SUM=$(( ${CYCLE_FLOW_SUM:-0} + LAST_CYCLE_SEC ))
      CYCLE_FLOW_N=$(( ${CYCLE_FLOW_N:-0} + 1 ))
      if [ "${UI_OK:-0}" != "1" ] && [ "$(fg_pkg)" = "$PKG" ]; then search6_blind_flow || true; fi
      case $rrc in
        0) next_reward=$(now_s); next_reward=$((next_reward + REWARD_INTERVAL)) ;;
        1) next_reward=$(( $(now_s) + REWARD_RETRY )) ;;
        2)
          if user_using_other_app; then
            next_reward=$(now_s)
          else
            next_reward=$(( $(now_s) + REWARD_PAGE_RETRY ))
          fi
          ;;
        3) next_reward=$(( $(now_s) + AD_COOLDOWN_RETRY )) ;;
        4) next_reward=$(( $(now_s) + 8 )) ;;
        *) next_reward=$(( $(now_s) + REWARD_PAGE_RETRY )) ;;
      esac
      guard_counter=0
      continue
    fi

    # 광고 우선 모드이거나 영상 120분이 끝났으면 피드 스와이프 대신 광고 타이머만 대기 (단 광고 쿨다운 중에는 피드 스와이프 진행)
    if [ "$AD_MODE" != "off" ] && [ "$ADS_TODAY" -lt "$DAILY_AD_MAX" ] \
       && [ "$now" -ge "${AD_PAUSED_UNTIL:-0}" ] \
       && { [ "$AD_PRIORITY" = "1" ] || { [ "$DAILY_REWARD_MAX" -gt 0 ] && [ "$REWARDS_TODAY" -ge "$DAILY_REWARD_MAX" ]; }; }; then
      if [ "$now" -lt "$next_reward" ]; then
        nap 5
        continue
      fi
    fi

    if [ "$guard_counter" -ge "$GUARD_EVERY" ]; then
      guard_counter=0
      guard_screen
      # 흰 화면(텍스트 없음) 또는 같은 화면이 계속 유지되면 복구 → 안 되면 앱 재시작
      if [ "$UI_OK" = "1" ]; then
        local sig; sig=$(ui_sig)
        if [ -z "$sig" ] || [ "$sig" = "0/" ]; then
          stuck=$((stuck + 1))
          log WARN "빈 화면/흰 화면 감지 (stuck=$stuck)"
          fb_send "WHITE_SCREEN stuck=$stuck"
          back; sleep 2
          ui_refresh || true
          sig=$(ui_sig)
          if [ -z "$sig" ] || [ "$sig" = "0/" ]; then
            if [ "$stuck" -ge 2 ]; then
              log WARN "흰 화면 지속 → 틱톡 앱 강제 재시작"
              fb_send "FORCE_RESTART reason=white_screen"
              A shell am force-stop "$PKG" >/dev/null 2>&1 || true
              sleep 2
              launch_tiktok; sleep 4
              stuck=0
            fi
          else
            stuck=0
          fi
        elif [ -n "$stuck_sig" ] && [ "$sig" = "$stuck_sig" ]; then
          stuck=$((stuck + 1))
          [ "$stuck" -ge 2 ] && {
            log WARN "화면 변화 없음 — 뒤로가기 + 강한 스와이프"
            back; sleep 1
            hard_swipe; sleep 1
            tap $((W * 10 / 100)) $((H * 92 / 100)); sleep 1
            stuck=0
          }
        else
          stuck=0
        fi
        stuck_sig="$sig"
      fi
      fg=$(fg_pkg)
      [ "$fg" != "$PKG" ] && { handle_away "${fg:-unknown}"; continue; }
    fi

    do_swipe
    SWIPES=$((SWIPES + 1)); guard_counter=$((guard_counter + 1)); fb_counter=$((fb_counter + 1))

    if [ "$fb_counter" -ge 10 ]; then
      fb_counter=0
      fb_send "SWIPES n=$SWIPES t=$(date '+%H:%M')"
      save_state
    fi
    now=$(now_s)
    if [ $(( now - last_hb )) -ge "$HEARTBEAT" ]; then
      last_hb=$now
      log INFO "진행: ${SWIPES}편 / 리워드 ${REWARDS}회 / 복귀 ${BOUNCES}회"
      local _hbcnt _hbpt=""
      _hbcnt=$(grep -c . "$STATE_DIR/bad_card_y" 2>/dev/null || echo 0)
      case "${POINTS_LAST:-}" in ''|*[!0-9]*) : ;; *) _hbpt=" bal=${POINTS_LAST}${POINTS_UNIT}" ;; esac
      fb_send "HEARTBEAT up=$(( now - START_TS ))s swipes=$SWIPES rewards=$REWARDS returns=$BOUNCES today=$ADS_TODAY/$DAILY_AD_MAX bad=$_hbcnt${_hbpt}"
      # 1229b: 광고·리워드 효율 요약(STATS) — STATS_EVERY(기본 30분)마다 한 줄. HEARTBEAT 형식은 그대로.
      if [ $(( now - ${LAST_STATS_TS:-0} )) -ge "${STATS_EVERY:-1800}" ]; then
        LAST_STATS_TS=$now
        fb_send "$(ad_stats_line)"
      fi
      save_state
      # ADB 연결이 끊겼는지 (재부팅·무선 디버깅 꺼짐) 점검
      if ! adb_ok; then
        log WARN "ADB 연결이 끊겼습니다 — 재연결 시도"
        fb_send "ADB_LOST swipes=$SWIPES"
        if ! adb_connect; then
          log ERROR "ADB 재연결 실패 — 무선 디버깅을 다시 켜고 'bash $SELF connect' 후 시작해 주세요"
          return 1
        fi
        log INFO "ADB 재연결됨"
        fb_send "ADB_BACK"
      fi
    fi

    # 20초 간격 — 점검·스와이프에 쓴 시간을 빼고 남은 만큼만 대기
    wait_left=$(( SWIPE_WAIT - ( $(now_s) - t_cycle ) ))
    [ "$wait_left" -lt 0 ] && wait_left=0
    while [ "$wait_left" -gt 0 ]; do
      [ -f "$STOP_FILE" ] && return 0
      sleep 1
      wait_left=$((wait_left - 1))
    done
  done
}

# ---------------------------------------------------------------- 정리
CLEANED=0
cleanup() {
  local reason="${1:-EXIT}"
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  log INFO "종료($reason) — 편당 ${SWIPES}회 스와이프, 리워드 ${REWARDS}회"
  fb_send "STOP reason=$reason swipes=$SWIPES rewards=$REWARDS cycles=$CYCLES returns=$BOUNCES pauses=$PAUSES up=$(( $(now_s) - START_TS ))s"
  stay_awake_off
  command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock 2>/dev/null
  rm -f "$PAUSE_FILE" 2>/dev/null
  # 1229b: 중단 직후 남은 임시 파일 정리(장기 실행 중 누적 방지)
  rm -f "$STATE_DIR"/*.tmp "$STATE_DIR"/*.tmp.* 2>/dev/null || true
  release_lock
  save_state 2>/dev/null
  return 0
}

on_signal() { cleanup "SIGNAL"; exit 0; }

# ---------------------------------------------------------------- 명령들
cmd_setup() {
  echo "──────────────────────────────────────────────"
  echo " 틱톡 라이트 ADB 자동화 · 설치/페어링"
  echo "──────────────────────────────────────────────"
  if ! command -v pkg >/dev/null 2>&1; then
    echo "! Termux 에서 실행해 주세요."
    return 1
  fi
  echo "[1/4] 패키지 확인..."
  local need=""
  command -v adb >/dev/null 2>&1 || need="$need android-tools"
  command -v curl >/dev/null 2>&1 || need="$need curl"
  [ -z "$AWK" ] && need="$need gawk"
  if [ -n "$need" ]; then
    echo "    설치:$need"
    pkg install -y $need || { echo "! 설치 실패. 'pkg update -y' 후 다시 실행"; return 1; }
  else
    echo "    adb/curl 이미 있음"
  fi
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null

  echo
  echo "[2/4] 폰에서 무선 디버깅 켜기"
  echo "    설정 → 휴대전화 정보 → 소프트웨어 정보 → 빌드번호 7번 탭"
  echo "    설정 → 개발자 옵션 → '무선 디버깅' 켜기"
  echo "    '무선 디버깅' 누르기 → '페어링 코드로 기기 페어링'"
  echo "    이 폰의 Wi-Fi IP: $ADB_HOST  (다르면 ADB_HOST=192.168.x.x bash $SELF setup)"
  echo
  if [ -t 0 ]; then
    local pport pcode cport pair_addr ph pp cport_in
    pair_addr=$(discover_pair_addr)
    ph=$(printf '%s' "$pair_addr" | cut -d' ' -f1)
    pp=$(printf '%s' "$pair_addr" | cut -d' ' -f2)
    if [ -n "$pp" ]; then
      echo "    페어링 창 자동 발견: ${ph:-$ADB_HOST}:$pp"
      read -r -p "[3/4] 페어링 포트 [$pp]: " pport
      pport=${pport:-$pp}
      if [ -n "$ph" ] && [ "$ph" != "$ADB_HOST" ]; then
        ADB_HOST="$ph"; save_cfg HOST "$ADB_HOST"
      fi
    else
      read -r -p "[3/4] 페어링 포트(6자리 코드 화면에 표시): " pport
    fi
    read -r -p "      6자리 페어링 코드: " pcode
    if [ -n "$pport" ] && [ -n "$pcode" ]; then
      echo "    adb pair $ADB_HOST:$pport"
      A pair "$ADB_HOST:$pport" "$pcode"
      echo "    (실패하면 페어링 창에 나오는 IP:포트를 그대로: ADB_HOST=<IP> bash $SELF pair <포트> <6자리>)"
    fi
    echo
    echo "[4/4] 연결 포트 — '무선 디버깅' 화면 상단 'IP 주소 및 포트'의 포트"
    cport=$(discover_port)
    if [ -n "$cport" ]; then
      echo "    자동 발견: $cport  (그대로 엔터)"
      read -r -p "    포트 [$cport]: " cport_in
      [ -n "${cport_in:-}" ] && cport="$cport_in"
    else
      read -r -p "    포트 입력: " cport
    fi
    [ -n "$cport" ] && save_cfg PORT "$cport"
    adb_connect "${cport:-}"
    echo
    if adb_ok; then
      echo "✔ 연결 완료. 이제: bash $SELF once   (리워드 1회 테스트)"
      echo "               bash $SELF start  (무한 반복)"
    else
      echo "✘ 연결 실패 — '무선 디버깅'을 껐다 켜고 포트가 바뀌었는지 확인"
      echo "   확인: bash $SELF host"
    fi
  else
    echo "   (대화형 아님) 페어링:  adb pair $ADB_HOST:<페어링포트> <6자리>"
    echo "   연결:                  adb connect $ADB_HOST:<연결포트>"
    echo "   이후:                  bash $SELF connect <연결포트>"
  fi
  echo "──────────────────────────────────────────────"
}

cmd_host() { # 감지된 주소·설정값 확인 (진단용)
  echo "ADB_HOST     = ${ADB_HOST:-?}    (결정: ${ADB_HOST_SRC:-?})"
  echo "config HOST  = $(load_cfg HOST || echo '(없음)')    ($CFG_FILE)"
  echo "config PORT  = $(load_cfg PORT || echo '(없음)')"
  echo "자동 감지 IP = $(detect_lan_ip || true)"
  echo "adb          = $(command -v "$ADB_BIN" 2>/dev/null || echo '없음')"
  if command -v "$ADB_BIN" >/dev/null 2>&1; then
    local d; d=$(discover_addr || true)
    echo "mDNS 발견   = ${d:-없음}   (adb mdns services)"
    echo "연결 기기   = $(adb_serials 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
  fi
  return 0
}

cmd_pair() { # cmd_pair <페이링포트|IP:포트> <6자리 코드>
  local tgt="${1:-}" code="${2:-}"
  if [ -z "$tgt" ] || [ -z "$code" ]; then
    echo "사용: bash $SELF pair <페이링포트> <6자리 코드>"
    return 1
  fi
  case "$tgt" in
    *:* ) : ;;
    * ) tgt="$ADB_HOST:$tgt" ;;
  esac
  echo "adb pair $tgt"
  A pair "$tgt" "$code"
  echo "이제: bash $SELF connect <연결포트>   (포트를 모르면 그냥: bash $SELF connect)"
}

cmd_connect() {
  adb_connect "${1:-}" || return 1
  A devices 2>/dev/null | sed 's/^/  /'
  local m
  m=$(ash "getprop ro.product.model" 2>/dev/null | tr -d '\r')
  [ -n "$m" ] && echo "  기기: $m"
  return 0
}

cmd_start() {
  mkdir -p "$STATE_DIR"
  RUN_LOG="$RUN_LOG_DIR/run-$(date '+%Y%m%d').log"
  rm -f "$STOP_FILE" 2>/dev/null
  acquire_lock || return $?
  trap on_signal INT TERM
  trap 'cleanup EXIT' EXIT

  if ! adb_ok; then
    log INFO "ADB 연결 없음 → 연결 시도"
    adb_connect || { log ERROR "ADB 연결 실패"; fb_send "ADB_FAIL host=$(hostname -s 2>/dev/null || echo ?)"; exit 3; }
  fi
  if ! wm_size; then
    log ERROR "화면 크기를 읽지 못했습니다 (wm size)"
    fb_send "WM_FAIL host=$(hostname -s 2>/dev/null || echo ?)"
    exit 3
  fi
  DEV_MODEL=$(ash "getprop ro.product.model" 2>/dev/null | tr -d '\r')
  TIKTOK_ACT="$(load_cfg ACT || true)"
  [ -z "$TIKTOK_ACT" ] && TIKTOK_ACT=$(resolve_activity || true)
  [ -n "$TIKTOK_ACT" ] && { save_cfg ACT "$TIKTOK_ACT"; log INFO "틱톡 액티비티: $TIKTOK_ACT"; }
  stay_awake_on
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null
  if [ "$FB_ON" = "1" ]; then
    log INFO "비서실 로그 로그인 중..."
    fb_login && dbg "fb 토큰 ok" || log WARN "비서실 로그 실패 — 로컬 로그만 남깁니다"
  else
    log INFO "원격 로그 꺼짐(FB_ON=0) — 로컬에만 기록"
  fi
  run_loop
  cleanup "END"
}

cmd_once() {
  mkdir -p "$STATE_DIR"
  RUN_LOG="$RUN_LOG_DIR/run-$(date '+%Y%m%d').log"
  rm -f "$STOP_FILE" 2>/dev/null
  acquire_lock || return $?
  trap 'cleanup EXIT' EXIT
  adb_ok || adb_connect || { log ERROR "ADB 연결 실패"; exit 3; }
  wm_size || { log ERROR "화면 크기 확인 실패"; exit 3; }
  DEV_MODEL=$(ash "getprop ro.product.model" 2>/dev/null | tr -d '\r')
  fb_login || true
  ensure_screen || exit 1
  reward_flow
  local rc=$?
  log INFO "once 결과: $rc (0=수령, 1=아직/못찾음, 2=화면 진입 실패)"
  cleanup "ONCE"
  return 0
}

cmd_bg() { # 백그라운드로 시작 (Termux 창을 닫아도 돌게)
  mkdir -p "$STATE_DIR"
  local w=0
  while [ $w -lt 10 ] && [ -d "$LOCK_DIR" ] && kill -0 "$(cat "$LOCK_DIR/pid" 2>/dev/null)" 2>/dev/null; do
    sleep 0.5; w=$((w + 1))
  done
  if [ -d "$LOCK_DIR" ] && kill -0 "$(cat "$LOCK_DIR/pid" 2>/dev/null)" 2>/dev/null; then
    echo "이미 실행 중입니다."; return 0
  fi
  rm -rf "$LOCK_DIR" 2>/dev/null || true
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null
  # 1229b: bg.log 가 계속 커지지 않게 1MB 를 넘으면 뒤쪽 300줄만 남긴다(장기 실행 파일 팽창 가드)
  if [ -f "$STATE_DIR/bg.log" ]; then
    local _bsz
    _bsz=$(wc -c <"$STATE_DIR/bg.log" 2>/dev/null | tr -d ' ')
    case "$_bsz" in ''|*[!0-9]*) _bsz=0 ;; esac
    if [ "$_bsz" -gt 1048576 ]; then
      tail -n 300 "$STATE_DIR/bg.log" >"$STATE_DIR/bg.log.tmp" 2>/dev/null && mv -f "$STATE_DIR/bg.log.tmp" "$STATE_DIR/bg.log" 2>/dev/null || true
    fi
  fi
  nohup bash "$SCRIPT_PATH" start >>"$STATE_DIR/bg.log" 2>&1 &
  sleep 2
  cmd_status
}

cmd_stop() {
  if [ ! -d "$LOCK_DIR" ]; then
    echo "실행 중인 인스턴스가 없습니다."
    return 0
  fi
  touch "$STOP_FILE"
  local pid
  pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    echo "중지 신호 전송 (PID $pid)"
    local i=0
    while [ $i -lt 20 ] && kill -0 "$pid" 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    kill -0 "$pid" 2>/dev/null && { kill -TERM "$pid" 2>/dev/null; sleep 1; }
  fi
  local j=0
  while [ $j -lt 10 ] && [ -d "$LOCK_DIR" ]; do sleep 0.3; j=$((j + 1)); done
  rm -f "$STOP_FILE"
  echo "중지됨."
}

cmd_status() {
  if [ -d "$LOCK_DIR" ]; then
    local pid
    pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      echo "실행 중 (PID $pid)"
    else
      echo "락 폴더만 남음 (PID ${pid:-?} 없음)"
    fi
  else
    echo "실행 중 아님"
  fi
  if [ -r "$STATE_FILE" ]; then
    echo "────────────────────────────"
    sed 's/^/  /' "$STATE_FILE"
    local up now st
    now=$(now_s); st=$(sed -n 's/^START=//p' "$STATE_FILE" | tail -1)
    case "$st" in ''|*[!0-9]*) : ;; *) echo "  UPTIME=$(( now - st ))s" ;; esac
  fi
  if adb_ok; then
    local fg; fg=$(fg_pkg)
    echo "────────────────────────────"
    echo "  ADB: 연결됨 (${ADB_TARGET:-$ADB_HOST})"
    echo "  현재 앱: ${fg:-?}"
  else
    echo "  ADB: 연결 안 됨 (호스트 $ADB_HOST)"
  fi
}

cmd_logs() {
  local f
  f=$(ls -1t "$RUN_LOG_DIR"/run-*.log 2>/dev/null | head -1)
  [ -z "$f" ] && { echo "로그 없음"; return 0; }
  echo "== $f =="
  tail -n "${1:-30}" "$f"
}

cmd_restore() {
  local v
  v="${1:-0}"
  ash "svc power stayon false" >/dev/null 2>&1
  ash "settings put global stay_on_while_plugged_in $v" >/dev/null 2>&1
  echo "stay_on_while_plugged_in=$v 로 복구"
}

cmd_selftest() {
  local fail=0
  echo "── 자체 점검 (기기 없이) ──"
  echo "  awk=${AWK:-없음}  curl=$(command -v curl >/dev/null 2>&1 && echo 있음 || echo 없음)"
  [ -z "$AWK" ] && { echo "✘ awk 없음 — pkg install gawk"; fail=1; }

  # 1) JSON 이스케이프
  local esc
  esc=$(json_escape 'a"b\c
d	e')
  case "$esc" in *'"'*|*'\'*) echo "✘ json_escape"; fail=1 ;; *) echo "✔ json_escape" ;; esac

  # 2) XML 파서
  local t
  t=$(printf '%s' '<hierarchy><node index="0" text="포인트 받기" content-desc="" bounds="[100,1200][400,1300]" clickable="true" /><node index="1" text="" content-desc="홈" bounds="[0,2700][288,2860]" clickable="true" /></hierarchy>' \
    | sed 's/<node /\n<node /g' | $AWK '
      {
        if ($0 !~ /^<node /) next
        t=""; d=""; b=""; c="-"
        if (match($0, / text="[^"]*"/))        t = substr($0, RSTART+7,  RLENGTH-8)
        if (match($0, / content-desc="[^"]*"/)) d = substr($0, RSTART+15, RLENGTH-16)
        if (match($0, /bounds="\[[0-9-]+,[0-9-]+\]\[[0-9-]+,[0-9-]+\]"/)) b = substr($0, RSTART+8, RLENGTH-9)
        if ($0 ~ /clickable="true"/) c = "C"
        if (t == "" && d == "") next
        printf "%s\t%s\t%s\t%s\n", c, t, d, b
      }')
  echo "$t" | grep -q '포인트 받기' && echo "✔ XML text 파싱" || { echo "✘ XML text 파싱"; fail=1; }
  echo "$t" | grep -q '홈.*\[0,2700\]\[288,2860\]' && echo "✔ XML content-desc/bounds" || { echo "✘ XML content-desc/bounds"; fail=1; }

  # 3) 좌표 계산
  local W=1440 H=3120 line cx cy
  UI_TABLE="$t"
  line=$(ui_match "포인트 받기" sub 0 100 | head -1)
  cx=$(printf '%s' "$line" | cut -f2); cy=$(printf '%s' "$line" | cut -f3)
  [ "$cx" = "250" ] && [ "$cy" = "1250" ] && echo "✔ 좌표 중심 계산 ($cx,$cy)" || { echo "✘ 좌표 중심 계산 ($cx,$cy)"; fail=1; }
  line=$(ui_match "홈" exact 88 100 | head -1)
  [ -n "$line" ] && echo "✔ 하단 탭 영역 필터" || { echo "✘ 하단 탭 영역 필터"; fail=1; }
  line=$(ui_match "포인트 받기" sub 88 100 | head -1)
  [ -z "$line" ] && echo "✔ 영역 밖 제외" || { echo "✘ 영역 밖 제외"; fail=1; }
  UI_TABLE=""

  # 3b) 앱 카드 수치 파싱 (광고 40회 / 20분 리워드 / 검색 6회)
  local p
  UI_TABLE=$(printf '%s\n' \
    $'C\t매일 광고 시청하기(12/40회)\t\t[80,1500][1360,1600]' \
    $'C\t현재 3/10번 놓았어요\t\t[80,2200][1360,2260]' \
    $'C\t2/6번 검색\t\t[80,3000][600,3060]')
  p=$(ui_pair "광고 시청하기")
  [ "$p" = "12 40" ] && echo "✔ 광고 카운터 파싱 ($p)" || { echo "✘ 광고 카운터 파싱 ($p)"; fail=1; }
  p=$(ui_pair "번 놓았어요")
  [ "$p" = "3 10" ] && echo "✔ 20분 리워드 수치 파싱 ($p)" || { echo "✘ 20분 리워드 수치 파싱 ($p)"; fail=1; }
  p=$(ui_pair "번 검색")
  [ "$p" = "2 6" ] && echo "✔ 검색 미션 수치 파싱 ($p)" || { echo "✘ 검색 미션 수치 파싱 ($p)"; fail=1; }
  p=$(ui_pair "광고 시청하기" 0 10)
  [ -z "$p" ] && echo "✔ 영역 밖 수치 제외" || { echo "✘ 영역 밖 수치 제외 ($p)"; fail=1; }
  # 제목과 수치가 다른 노드로 나뉜 경우 (실기기 덤프 형태)
  UI_TABLE=$(printf '%s\n' \
    $'C\t매일 광고 시청하기\t\t[80,1500][1000,1560]' \
    $'C\t(7/40회)\t\t[80,1570][600,1620]' \
    $'C\t20분마다 찾아오는 타임 혜택\t\t[80,2000][1360,2060]' \
    $'C\t현재 5/10번 놓았어요\t\t[80,2600][1360,2660]')
  p=$(ui_pair_below "매일 광고" 24)
  [ "$p" = "7 40" ] && echo "✔ 카드 제목 아래 수치 파싱 ($p)" || { echo "✘ 카드 제목 아래 수치 파싱 ($p)"; fail=1; }
  p=$(ui_pair_below "20분마다 찾아오는" 20)
  [ "$p" = "5 10" ] && echo "✔ 20분 카드 아래 수치 파싱 ($p)" || { echo "✘ 20분 카드 아래 수치 파싱 ($p)"; fail=1; }
  p=$(ui_pair "번 놓았어요")
  [ "$p" = "5 10" ] && echo "✔ 한 줄 리워드 수치 파싱 ($p)" || { echo "✘ 한 줄 리워드 수치 파싱 ($p)"; fail=1; }
  UI_TABLE=""

  # 3c) 진짜 광고 판정·광고 카드 후보 (12-16 실측: RewardAdActivity / 광고 카드가 화면 85% 위치)
  if is_ad_activity "com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.rich.reward.ui.RewardAdActivity"; then
    echo "✔ 광고 액티비티(RewardAdActivity) 인식"
  else echo "✘ 광고 액티비티 인식 실패"; fail=1; fi
  if is_ad_activity "com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.live.LivePlayActivity"; then
    echo "✘ 라이브 화면을 광고로 오인"; fail=1
  else echo "✔ 라이브 화면(LivePlayActivity)을 광고로 오인 안 함"; fi
  if is_live_activity "com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.live.LivePlayActivity"; then
    echo "✔ 라이브 액티비티 인식"
  else echo "✘ 라이브 액티비티 인식 실패"; fail=1; fi
  # 12-16 06:20 실제 로그 모양(BTNS 마지막 2650 = 85%): 옛 상한 82% 가 지우던 광고 카드 버튼이 후보에 들어와야 한다
  local s_scan c_list
  s_scan='KIND=REWARD_MAIN W=1440 H=3120 BANNER=2820 SLOTS=356:O,854:O,1520:O,2136:O,2650:O BTNS=356,854,1520,2136,2650 GRAYS=none CARDS=312:582,753:1278,1440:1893,2055:2379 GBOX=7 IMGC=none HASH=02d5cd8'
  c_list=$(ad_candidates "$s_scan" 5 | tr '\n' ' ')
  case " $c_list " in
    *" 2136 "*) echo "✔ 광고 후보에 배너 위 카드(2136) 포함" ;;
    *) echo "✘ 배너 위 카드 후보 누락 ($c_list)"; fail=1 ;;
  esac
  case " $c_list " in
    *" 2650 "*) echo "✔ 광고 후보에 85% 위치 버튼(2650) 포함" ;;
    *) echo "✘ 85% 위치 버튼 누락 — 옛 82% 상한 ($c_list)"; fail=1 ;;
  esac
  # 그림 카드(잭팟·캔디병 이벤트) 안 버튼은 후보에서 빼야 웹뷰 이벤트를 열지 않는다
  c_list=$(ad_candidates 'KIND=REWARD_MAIN W=1440 H=3120 BANNER=-1 SLOTS=1400:O,2650:O BTNS=1400,2650 GRAYS=none CARDS=1200:2500,2500:2900 GBOX=none IMGC=1200:2500 HASH=x' 5 | tr '\n' ' ')
  case " $c_list " in
    *" 1400 "*) echo "✘ 그림 카드 안 버튼(1400)이 후보에 남음 ($c_list)"; fail=1 ;;
    *) echo "✔ 그림 카드(IMGC) 안 버튼 제외" ;;
  esac

  # live_card_y(2136) 로 기록된 버튼은 일반 후보 뒤로 밀린다(카드 안 버튼이 먼저)
  ( _td=$(mktemp -d); STATE_DIR="$_td"; printf '2136 %s' "$(date +%s)" >"$STATE_DIR/live_card_y"
    _c=$(ad_candidates "$s_scan" 5 | tr '\n' ' ')
    rm -rf "$_td"
    _first=${_c%% *}
    case "$_c" in
      "2136 "*|"" ) echo "✘ 라이브 카드(live_card_y=2136) 가 여전히 1순위 ($_c)"; exit 1 ;;
    esac
    case " $_c " in
      *" 2650 "*) echo "✔ 카드 밖 버튼(2650) 후보 포함" ;;
      *) echo "✘ 카드 밖 버튼(2650) 누락 ($_c)"; exit 1 ;;
    esac
    echo "✔ 라이브 카드(live_card_y=2136) 후순위 → 첫 후보 $_first" )
  [ $? -ne 0 ] && fail=1

  # 12-16: '광고 아님'으로 판명된 자리(bad_card_y)는 다음 사이클부터 일반 후보 뒤로 밀린다
  ( _td=$(mktemp -d); STATE_DIR="$_td"; printf '%s %s\n' 1520 "$(date +%s)" >"$STATE_DIR/bad_card_y"
    _c=$(ad_candidates "$s_scan" 5 | tr '\n' ' ')
    rm -rf "$_td"
    _first=${_c%% *}
    [ "$_first" = "1520" ] && { echo "✘ 광고 아님 자리(bad_card_y=1520)가 1순위 ($_c)"; exit 1; }
    case " $_c " in
      *" 1520 "*) echo "✘ bad_card_y(1520)가 후보에 포함됨 ($_c)"; exit 1 ;;
      *) echo "✔ 광고 아님 자리(bad_card_y=1520) 후보 제외 확인" ;;
    esac
    echo "✔ 광고 아님 자리(bad_card_y=1520) 후순위 → 첫 후보 $_first" )
  [ $? -ne 0 ] && fail=1

  # ad_card_y 로 확정된 자리는 bad_card_y 에 있어도 무시된다(진짜 광고를 밀어내지 않는다)
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    printf '1520' >"$STATE_DIR/ad_card_y"; printf '%s %s\n' 1520 "$(date +%s)" >"$STATE_DIR/bad_card_y"
    _c=$(ad_candidates "$s_scan" 5 | head -1)
    rm -rf "$_td"
    [ "$_c" = "1520" ] && echo "✔ 확정 광고(ad_card_y=1520)는 bad_card_y 에 있어도 1순위" || { echo "✘ 확정 광고가 후순위로 밀림 (first=$_c)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # mark_bad_card_y: 같은 자리는 한 번만, 최근 8곳만 남기고, ad_card_y 자리는 기록하지 않는다
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    mark_bad_card_y 2650; mark_bad_card_y 2655; mark_bad_card_y 1520; mark_bad_card_y 350; mark_bad_card_y 850
    _n=$(grep -c . "$STATE_DIR/bad_card_y")
    _has1520=$(awk '$1+0==1520' "$STATE_DIR/bad_card_y" | grep -c . )
    mark_bad_card_y 350
    _n2=$(grep -c . "$STATE_DIR/bad_card_y")
    printf '1520' >"$STATE_DIR/ad_card_y"; mark_bad_card_y 1520
    _n3=$(grep -c . "$STATE_DIR/bad_card_y")
    rm -rf "$_td"
    [ "$_n" -le 8 ] || { echo "✘ bad_card_y 최대 8곳 초과 ($_n)"; exit 1; }
    [ "$_has1520" = "1" ] || { echo "✘ 최근 8곳 유지 실패(1520 사라짐)"; exit 1; }
    [ "$_n2" = "$_n" ] || { echo "✘ 같은 자리 중복 기록 ($_n → $_n2)"; exit 1; }
    echo "✔ bad_card_y 기록·중복제거·최근 8곳·확정광고 제외 (n=$_n)" )
  [ $? -ne 0 ] && fail=1

  # bad_card_is: 오래된(10분 초과) 기록은 후순위 대상이 아니다
  ( _td=$(mktemp -d); STATE_DIR="$_td"; printf '%s %s\n' 2650 $(( $(date +%s) - 3600 )) >"$STATE_DIR/bad_card_y"
    if bad_card_is 2650; then _r=old_deferred; else _r=fresh; fi
    rm -rf "$_td"
    [ "$_r" = "fresh" ] && echo "✔ 오래된 bad_card_y(1시간 전)는 제외" || { echo "✘ 오래된 bad_card_y 가 계속 후순위"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 12-27 1227a: 검색 오탭은 '같은 스크롤 구역' 서명(wrong_slot_sig)으로 BAD_WRONG_SLOT_SEC(1229a부터 8h) 기억하고,
  # 진짜 광고와 dy 가 겹쳐도(683~685) 다른 스크롤 구역의 광고 자리는 막지 않는다
  local s_wrong s_wrong2 s_good
  s_wrong='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1806 SLOTS=363:O,1122:O,1638:O,2396:O BTNS=363,1122,1638,2396 GRAYS=none CARDS=312:879,1041:1365,1536:2154,2316:2529 GBOX=312:879 IMGC=1536:2154 HASH=bd'
  s_wrong2='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1809 SLOTS=364:O,1124:O,1640:O,2398:O BTNS=364,1124,1640,2398 GRAYS=none CARDS=312:882,1044:1365,1539:2154,2319:2532 GBOX=312:882 IMGC=1539:2154 HASH=bb'
  s_good='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1923 SLOTS=595:O,1240:O,1754:O,2514:O BTNS=595,1240,1754,2514 GRAYS=none CARDS=516:996,1161:1482,1653:2271 GBOX=none IMGC=1653:2271 HASH=3d44be346049'
  [ "$(ad_layout_dys "$s_wrong" 1806)" = "1443,684,168,-590" ] && echo "✔ ad_layout_dys 스크롤 구역 서명" || { echo "✘ ad_layout_dys ($(ad_layout_dys "$s_wrong" 1806))"; fail=1; }
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    _before=$(ad_candidates "$s_wrong" 5 | head -1)
    mark_wrong_slot_sig "$s_wrong" 1806 1122
    _after=$(ad_candidates "$s_wrong" 5 | tr '\n' ' ')
    _drift=$(wrong_slot_blocked_dys "$s_wrong2" 1809 | wc -w)
    _good=$(ad_candidates "$s_good" 5 | head -1)
    printf '1443,684,168,-590 684 %s\n' $(( $(date +%s) - ${BAD_WRONG_SLOT_SEC:-28800} - 1 )) >"$STATE_DIR/wrong_slot_sig"
    _ex=$(wrong_slot_blocked_dys "$s_wrong" 1806 | wc -w)
    rm -rf "$_td"
    [ "$_before" = "1122" ] || { echo "✘ 오탭 전 첫 후보가 1122 가 아님 ($_before)"; exit 1; }
    case " $_after " in *" 1122 "*) echo "✘ 검색 오탭 자리(1122)가 같은 스크롤 구역에서 또 후보 ($_after)"; exit 1 ;; esac
    [ "$_drift" -ge 1 ] || { echo "✘ 살짝 밀린 같은 구역(1809)이 차단되지 않음"; exit 1; }
    [ "$_good" = "1240" ] || { echo "✘ 다른 구역의 진짜 광고(1240)가 막힘 ($_good)"; exit 1; }
    [ "$_ex" = "0" ] || { echo "✘ 만료된 오탭 기록이 아직 차단 ($_ex)"; exit 1; }
    echo "✔ 검색 오탭 = 같은 스크롤 구역 전체 차단(8h) · 다른 구역 광고 dy 683 은 통과 · 만료 무시" )
  [ $? -ne 0 ] && fail=1

  # 12-29 1229a: 12-28 실측 — 같은 스크롤 구역이 화면 아래 버튼 하나가 빠진 3버튼 배열로 보여도
  #   접두 일치로 차단한다([1453,685,169,-589] ↔ [1452,682,168], [684,168,-590,-966] ↔ [685,170,-589],
  #   [1452,682,168] ↔ [1454,684,170,-590]). 한 구역이 검색 오탭이면 그 구역의 다른 버튼도 누르지 않는다.
  #   진짜 광고 구역([1329,684,170,-590] — dy 684)은 접미가 같아도 절대 막히면 안 된다.
  local s_w3 s_w1 s_w4 s_w7 s_w8 s_g1
  s_w3='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1911 SLOTS=458:O,1226:O,1742:O,2500:O BTNS=458,1226,1742,2500 GRAYS=none CARDS=378:984,1146:1467,1641:2256,2421:2742 GBOX=378:984 IMGC=1641:2256 HASH=ac'
  s_w1='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1500 SLOTS=816:O,1332:O,2090:O,2466:O BTNS=816,1332,2090,2466 GRAYS=none CARDS=312:573,735:1059,1230:1848,2010:2223,2385:2709 GBOX=312:573 IMGC=1230:1848 HASH=w1'
  s_w4='KIND=REWARD_MAIN W=1440 H=3120 BANNER=2220 SLOTS=768:O,1538:O,2052:O BTNS=768,1538,2052 GRAYS=none CARDS=312:525,687:1293,1458:1779,1950:2568 GBOX=312:525,687:1293 IMGC=1950:2568 HASH=1c'
  s_w7='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1896 SLOTS=442:O,1212:O,1726:O,2486:O BTNS=442,1212,1726,2486 GRAYS=none CARDS=363:969,1131:1452,1626:2241,2406:2727 GBOX=363:969 IMGC=1626:2241 HASH=de'
  s_w8='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1299 SLOTS=614:O,1129:O,1888:O BTNS=614,1129,1888 GRAYS=none CARDS=534:855,1029:1644,1809:2130,2292:2781 GBOX=2292:2781 IMGC=1029:1644 HASH=34'
  s_g1='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1920 SLOTS=591:O,1236:O,1750:O,2510:O BTNS=591,1236,1750,2510 GRAYS=none CARDS=510:993,1155:1479,1650:2268 GBOX=none IMGC=1650:2268 HASH=7d'
  if ad_sig_match "1453,685,169,-589" "1452,682,168" && ! ad_sig_match "1329,684,170,-590" "684,170,-590"; then
    echo "✔ 서명 접두 일치(4→3버튼) 허용 · 진짜 광고 구역의 뒷부분(접미)은 불일치"
  else
    echo "✘ 서명 접두 일치 규칙"; fail=1
  fi
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    _before3=$(ad_candidates "$s_w3" 5 | tr '\n' ' ')
    mark_wrong_slot_sig "$s_w3" 1911 1226
    _same=$(ad_candidates "$s_w3" 5 | tr -d ' \n')
    _pref=$(ad_candidates "$s_w4" 5 | tr -d ' \n')
    _g1=$(ad_candidates "$s_g1" 5 | head -1)
    wrong_dy_blocked 458 1911 "$(wrong_slot_blocked_dys "$s_w3" 1911)"; _z=$?
    rm -rf "$_td"
    [ "$_before3" = "1226 458 2500 " ] || { echo "✘ 오탭 전 후보가 1226 458 2500 이 아님 ($_before3)"; exit 1; }
    [ -z "$_same" ] || { echo "✘ 구역 전체 차단 실패 — 같은 구역의 다른 후보가 남음 ($_same)"; exit 1; }
    [ -z "$_pref" ] || { echo "✘ 3버튼(접두) 같은 구역이 차단되지 않음 ($_pref)"; exit 1; }
    [ "$_g1" = "1236" ] || { echo "✘ 진짜 광고 구역([1329,684,170,-590])이 막힘 ($_g1)"; exit 1; }
    [ "$_z" = "0" ] || { echo "✘ 구역 전체 차단(dy 458 → 차단) 실패"; exit 1; }
    echo "✔ 검색 오탭 구역 = 구역 전체 차단(1226·458·2500) · 3버튼 접두 구역 차단 · 진짜 광고 구역(1236) 통과" )
  [ $? -ne 0 ] && fail=1
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    mark_wrong_slot_sig "$s_w1" 1500 816
    _w8=$(ad_candidates "$s_w8" 5 | tr -d ' \n')
    _g2=$(ad_candidates "$s_g1" 5 | head -1)
    rm -rf "$_td"
    [ -z "$_w8" ] || { echo "✘ [685,170,-589] 이 [684,168,-590,-966] 구역으로 차단되지 않음 ($_w8)"; exit 1; }
    [ "$_g2" = "1236" ] || { echo "✘ 진짜 광고 구역이 막힘 ($_g2)"; exit 1; }
    echo "✔ [684,168,-590,-966] 구역 기억 → [685,170,-589] 차단 · 진짜 광고 구역 통과" )
  [ $? -ne 0 ] && fail=1
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    mark_wrong_slot_sig "$s_w4" 2220 1538
    _w7=$(ad_candidates "$s_w7" 5 | tr -d ' \n')
    _g3=$(ad_candidates "$s_g1" 5 | head -1)
    rm -rf "$_td"
    [ -z "$_w7" ] || { echo "✘ [1454,684,170,-590] 이 [1452,682,168] 구역으로 차단되지 않음 ($_w7)"; exit 1; }
    [ "$_g3" = "1236" ] || { echo "✘ 진짜 광고 구역이 막힘 ($_g3)"; exit 1; }
    echo "✔ [1452,682,168] 구역 기억 → [1454,684,170,-590] 차단 · 진짜 광고 구역 통과" )
  [ $? -ne 0 ] && fail=1

  # 12-27 1227a: 확정 광고 캐시(ad_card_y)는 배너 상대오프셋(ad_card_dy)도 맞아야 쓴다 (08:08 실측 y=1638 Splash 오탭 방지)
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    printf '1550' >"$STATE_DIR/ad_card_y"; printf '685' >"$STATE_DIR/ad_card_dy"
    _c1=$(ad_candidates "$s_wrong" 5 | head -1)
    rm -rf "$_td"
    [ "$_c1" = "1122" ] && echo "✔ ad_card_dy 불일치 캐시(1550→1638) 거부 → 첫 후보 1122" || { echo "✘ ad_card_dy 검증 실패 (first=$_c1)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 12-29 1229b: bad_card_dy 구역 스코핑 — 12-28 05:31 레이아웃 A([2519,1945,1459,813,169])에서 '광고 아님'으로 배운
  #   dy 813/2519/1459 가 05:42 다른 레이아웃 B([1458,813,169,-591])의 정상 후보(1104·459)를 막아
  #   AD_BLIND_NO_SLOT 5연속 → NO_SLOT 폴백을 만들었다. 구역 서명이 다르면 dy 가 같아도 막지 않아야 한다.
  local s_bdA s_bdB s_bdA2
  s_bdA='KIND=REWARD_MAIN W=1440 H=3120 BANNER=2883 SLOTS=364:O,938:O,1424:O,2070:O,2714:O BTNS=364,938,1424,2070,2714 GRAYS=none CARDS=312:696,858:1182,1344:1827,1989:2442 GBOX=312:696 IMGC=none HASH=bdA'
  s_bdB='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1917 SLOTS=459:O,1104:O,1748:O,2508:O BTNS=459,1104,1748,2508 GRAYS=none CARDS=378:861,1023:1476,1647:2265 GBOX=none IMGC=1647:2265 HASH=bdB'
  s_bdA2='KIND=REWARD_MAIN W=1440 H=3120 BANNER=2886 SLOTS=367:O,941:O,1427:O,2073:O,2717:O BTNS=367,941,1427,2073,2717 GRAYS=none CARDS=312:699,858:1185,1344:1830,1989:2445 GBOX=312:699 IMGC=none HASH=bdA2'
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    mark_bad_card_dy 2070 2883 "$s_bdA"; mark_bad_card_dy 364 2883 "$s_bdA"; mark_bad_card_dy 1424 2883 "$s_bdA"
    _cB=$(ad_candidates "$s_bdB" 5 | tr '\n' ' ')
    if bad_card_dy_is 1104 1917 "$(ad_layout_dys "$s_bdB" 1917)"; then _xB=blocked; else _xB=ok; fi
    if bad_card_dy_is 2073 2886 "$(ad_layout_dys "$s_bdA2" 2886)"; then _yA=blocked; else _yA=free; fi
    _line=$(head -1 "$STATE_DIR/bad_card_dy")
    rm -rf "$_td"
    [ "$_cB" = "1104 459 2508 " ] || { echo "✘ bad_card_dy 구역 스코핑 — 다른 레이아웃 후보가 막힘 ($_cB)"; exit 1; }
    [ "$_xB" = "ok" ] || { echo "✘ bad_card_dy_is 다른 구역 오차단"; exit 1; }
    [ "$_yA" = "blocked" ] || { echo "✘ bad_card_dy_is 같은 구역(미세 이동) 차단 실패"; exit 1; }
    case "$_line" in 2519,1945,1459,813,169\ *) : ;; *) echo "✘ bad_card_dy 신규 3필드 포맷 아님 ($_line)"; exit 1 ;; esac
    echo "✔ bad_card_dy 구역 서명 스코핑 — 다른 레이아웃(B) 통과 · 같은 구역(±3px) 차단 · 신규 3필드 포맷" )
  [ $? -ne 0 ] && fail=1

  # 1229b: 구버전 2필드 bad_card_dy(<dy> <ts>) 는 하위 호환(dy 만 대조)으로 계속 차단
  ( _td=$(mktemp -d); STATE_DIR="$_td"; printf '813 %s\n' "$(date +%s)" >"$STATE_DIR/bad_card_dy"
    bad_card_dy_is 1104 1917 "1458,813,169,-591"; _rc=$?
    bad_card_dy_is 1748 1917 "1458,813,169,-591"; _rc2=$?
    rm -rf "$_td"
    [ "$_rc" = "0" ] && [ "$_rc2" = "1" ] && echo "✔ 구버전 bad_card_dy 2필드 하위 호환(dy 813 만 차단)" || { echo "✘ 구버전 bad_card_dy 호환 (rc=$_rc rc2=$_rc2)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 1229b: live_card_y 는 만료(LIVE_CARD_SEC)가 있어 오래된 절대 y 가 다른 레이아웃 후보를 막지 않는다
  #   (12-28 00:41 live y=2500 이 05:42 레이아웃의 2508 을 5시간 뒤에도 막아 NO_SLOT 에 기여)
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    printf '2500 %s' $(( $(date +%s) - ${LIVE_CARD_SEC:-3600} - 1 )) >"$STATE_DIR/live_card_y"
    if bad_card_is 2508; then _v=blocked; else _v=free; fi
    printf '2500 %s' "$(date +%s)" >"$STATE_DIR/live_card_y"
    if bad_card_is 2508; then _v2=blocked; else _v2=free; fi
    printf '2500' >"$STATE_DIR/live_card_y"
    if bad_card_is 2508; then _v3=blocked; else _v3=free; fi
    rm -rf "$_td"
    [ "$_v" = "free" ] && [ "$_v2" = "blocked" ] && [ "$_v3" = "free" ] && echo "✔ live_card_y 만료(1h) — 만료·구버전 단일값 통과, 유효할 때만 후순위" || { echo "✘ live_card_y 만료 ($_v/$_v2/$_v3)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 1229b: UI 덤프 직후 실패하면 같은 화면에서 곧바로 재시도하지 않는다(리워드 화면 12초 타임아웃 반복 절감)
  ( UI_OK=0; UI_LAST_FAIL_TS=$(now_s); _calls=0
    ui_refresh() { _calls=$((_calls + 1)); UI_OK=0; UI_TABLE=""; UI_RAW=""; return 1; }
    ui_refresh_opt; _r1=$?; _c1=$_calls
    UI_LAST_FAIL_TS=$(( $(now_s) - 30 )); _calls=0
    ui_refresh_opt; _r2=$?; _c2=$_calls
    [ "$_r1" = "1" ] && [ "$_c1" = "0" ] && [ "$_r2" = "1" ] && [ "$_c2" = "1" ] && echo "✔ ui_refresh_opt — 방금 실패면 재시도 생략, 25초 후·성공 상태면 재시도" || { echo "✘ ui_refresh_opt ($_r1/$_c1/$_r2/$_c2)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 1229b: 경량 효율 요약 STATS 한 줄 (HEARTBEAT 형식은 그대로)
  ( AD_TRIES=4; AD_OKS=3; WRONG_SLOT_CNT=2; NOT_AD_CNT=1; NO_START_CNT=1; NO_SLOT_CNT=0; FALLBACK_CNT=1; RETURN_FAIL_CNT=1
    LAST_CYCLE_SEC=42; CYCLES=5; REWARDS=2; CYCLE_FLOW_SUM=120; CYCLE_FLOW_N=4; START_TS=$(now_s)
    _l=$(ad_stats_line)
    case "$_l" in
      "STATS up="*" cyc=5 reward=2 ad_start=4 ad_done=3 rate=75% wrong_slot=2 not_ad=1 no_start=1 no_slot=0 fallback=1 ret_fail=1 last_cycle=42s avg_cycle=30s") : ;;
      *) exit 1 ;;
    esac
    AD_TRIES=0; AD_OKS=0; CYCLE_FLOW_N=0; CYCLE_FLOW_SUM=0; START_TS=$(now_s)
    _l2=$(ad_stats_line)
    case "$_l2" in *"rate=- "*"avg_cycle=-") exit 0 ;; *) exit 1 ;; esac ) \
    && echo "✔ ad_stats_line 효율 요약(rate·카운터·last/avg cycle)" || { echo "✘ ad_stats_line"; fail=1; }

  # 12-27 1227a: 광고 탐색 실패 백오프 600 → 1200 → 1800(상한)초, 성공(AD_DONE) 시 초기화
  ( _td=$(mktemp -d); STATE_DIR="$_td"
    _b1=$(ad_fallback_cooldown); _b2=$(ad_fallback_cooldown); _b3=$(ad_fallback_cooldown); _b4=$(ad_fallback_cooldown)
    rm -f "$STATE_DIR/ad_fallback_streak"; _b5=$(ad_fallback_cooldown)
    rm -rf "$_td"
    [ "$_b1$_b2$_b3$_b4$_b5" = "600120018001800600" ] && echo "✔ 광고 실패 백오프 600→1200→1800→1800, 리셋 후 600" || { echo "✘ 백오프 ($_b1 $_b2 $_b3 $_b4 $_b5)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 12-27 1227a: AD_BLIND_NO_SLOT 연속 횟수별 처리 (3·4회=포인트 탭 재진입 재스캔, 5회 이상=쿨다운)
  [ "$(ad_no_slot_stage 1)/$(ad_no_slot_stage 2)/$(ad_no_slot_stage 3)/$(ad_no_slot_stage 4)/$(ad_no_slot_stage 5)/$(ad_no_slot_stage 6)" = "retry/retry/reseek/reseek/cooldown/cooldown" ] && echo "✔ NO_SLOT 3·4회 재진입 재스캔 · 5회부터 쿨다운 상한" || { echo "✘ NO_SLOT 단계 ($(ad_no_slot_stage 1)/$(ad_no_slot_stage 3)/$(ad_no_slot_stage 5))"; fail=1; }

  # 카드 범위(CARDS) 밖 버튼은 배너·이벤트 CTA 로 보고 후순위(12-16 실측: 눌렀다 하면 SplashActivity)
  if y_in_cards 2136 '312:582,753:1278,1440:1893,2055:2379'; then echo "✔ 카드 안 버튼 판정(2136)"; else echo "✘ 카드 안 버튼 판정 실패"; fail=1; fi
  if y_in_cards 2650 '312:582,753:1278,1440:1893,2055:2379'; then echo "✘ 카드 밖 버튼(2650)을 카드 안으로 판정"; fail=1; else echo "✔ 카드 밖 버튼 판정(2650)"; fi

  # 12-17 상단 출금/교환 버튼 대역(y 60~65%, ≈1930)은 교환 센터→KCP 팝업을 열어서 후보에서 빠져야 한다
  c_list=$(ad_candidates 'KIND=REWARD_MAIN W=1440 H=3120 BANNER=2304 SLOTS=722:O,1490:O,1930:O,2135:O BTNS=722,1490,1930,2135 GRAYS=none CARDS=312:477,642:1248,1410:1863,1851:2064,2034:2652 GBOX=none IMGC=none HASH=x' 5 | tr '\n' ' ')
  case " $c_list " in
    *" 1930 "*) echo "✘ 상단 출금/교환 버튼(1930, 61.9%)이 후보에 남음 ($c_list)"; fail=1 ;;
    *) echo "✔ 상단 출금/교환 버튼 대역(60~65%) 광고 후보 제외" ;;
  esac

  # 12-28 1228a: 포인트 잔액 파싱 + 당일 delta (일일 최초·변화 시에만 로그)
  local pt_table
  pt_table=$(printf '%s\n' \
    $'-\tTikTok Lite\t\t[480,150][1010,280]' \
    $'C\t12,969\t\t[1040,160][1270,280]' \
    $'-\tP\t\t[1000,170][1040,270]' \
    $'C\t매일 광고 시청하기(13/40회)\t\t[80,1620][1000,1720]')
  p=$(parse_points_balance "$pt_table" 1440 3120)
  [ "$p" = "bal=12969 unit=P src=top_pill" ] && echo "✔ 잔액 파싱: 상단 우측 알약 ($p)" || { echo "✘ 잔액 파싱 top_pill ($p)"; fail=1; }
  # 자리수별(오도미터) 노드
  pt_table=$(printf '%s\n' \
    $'-\t1\t\t[1090,200][1120,270]' \
    $'-\t2\t\t[1120,200][1150,270]' \
    $'-\t,\t\t[1150,200][1170,270]' \
    $'-\t9\t\t[1170,200][1200,270]' \
    $'-\t6\t\t[1200,200][1230,270]' \
    $'-\t9\t\t[1230,200][1260,270]' \
    $'C\t매일 광고 시청하기(13/40회)\t\t[80,1620][1000,1720]')
  p=$(parse_points_balance "$pt_table" 1440 3120)
  [ "$p" = "bal=12969 unit=P src=top_split" ] && echo "✔ 잔액 파싱: 자리수별 숫자 노드 ($p)" || { echo "✘ 잔액 파싱 top_split ($p)"; fail=1; }
  # 단위가 붙은 글자(원)
  pt_table=$(printf '%s\n' \
    $'-\t₩12,969\t\t[100,300][500,360]' \
    $'C\t매일 광고 시청하기(13/40회)\t\t[80,1620][1000,1720]')
  p=$(parse_points_balance "$pt_table" 1440 3120)
  [ "$p" = "bal=12969 unit=KRW src=currency" ] && echo "✔ 잔액 파싱: 단위 붙은 금액 ($p)" || { echo "✘ 잔액 파싱 currency ($p)"; fail=1; }
  # 구 UI: '보유 포인트' 라벨 뒤 한 글자씩 나뉜 숫자
  pt_table=$(printf '%s\n' \
    $'-\t보유 포인트\t\t[100,300][400,340]' \
    $'-\t5\t\t[420,300][450,340]' \
    $'-\t,\t\t[450,300][465,340]' \
    $'-\t5\t\t[465,300][495,340]' \
    $'-\t9\t\t[495,300][525,340]' \
    $'-\t2\t\t[525,300][555,340]' \
    $'-\t=\t\t[570,300][600,340]' \
    $'-\t₩\t\t[610,300][640,340]' \
    $'-\t5\t\t[640,300][670,340]' \
    $'-\t,\t\t[670,300][685,340]' \
    $'-\t5\t\t[685,300][715,340]' \
    $'-\t9\t\t[715,300][745,340]' \
    $'-\t2\t\t[745,300][775,340]' \
    $'-\t출금하기\t\t[80,420][400,480]')
  p=$(parse_points_balance "$pt_table" 1440 3120)
  [ "$p" = "bal=5592 unit=P src=label" ] && echo "✔ 잔액 파싱: 보유 포인트 라벨 ($p)" || { echo "✘ 잔액 파싱 label ($p)"; fail=1; }
  # 잔액이 없는 화면(피드)은 추정하지 않는다
  pt_table=$(printf '%s\n' $'-\t드라마\t\t[353,124][562,327]' $'-\t추천\t\t[929,124][1087,327]')
  p=$(parse_points_balance "$pt_table" 1440 3120)
  [ -z "$p" ] && echo "✔ 잔액 없는 화면은 미검출" || { echo "✘ 잔액 없는 화면인데 추정 ($p)"; fail=1; }

  # 잔액 로그·일일 상태(delta) — 같은 값은 다시 남기지 않는다
  ( STATE_DIR=$(mktemp -d); FB_ON=0; RUN_LOG="$STATE_DIR/run.log"; : >"$RUN_LOG"
    W=1440; H=3120; UI_OK=1; DAILY_DATE=""; CHECKIN_DONE=0; RESERVE_DONE=0; REWARDS_TODAY=0; ADS_TODAY=0; SEARCH_DONE=0; LIKE_DONE=0
    POINTS_DAY_START=""; POINTS_LAST=""; POINTS_UNIT=""; touch "$STATE_DIR/ad_fix_v4"
    UI_TABLE=$(printf '%s\n' $'C\t12,969\t\t[1040,160][1270,280]' $'C\t매일 광고 시청하기(13/40회)\t\t[80,1620][1000,1720]')
    points_balance_sync || { rm -rf "$STATE_DIR"; echo "✘ points_balance_sync 실패"; exit 1; }
    _df="$STATE_DIR/daily_$(date +%Y%m%d)"
    _s=$(sed -n 's/^POINTS_DAY_START=//p' "$_df" | tail -1); _l=$(sed -n 's/^POINTS_LAST=//p' "$_df" | tail -1); _u=$(sed -n 's/^POINTS_UNIT=//p' "$_df" | tail -1)
    [ "$_s" = "12969" ] && [ "$_l" = "12969" ] && [ "$_u" = "P" ] || { rm -rf "$STATE_DIR"; echo "✘ 일일 잔액 저장 ($_s/$_l/$_u)"; exit 1; }
    grep -q 'POINTS_BALANCE bal=12969 unit=P src=top_pill delta=+0' "$RUN_LOG" || { rm -rf "$STATE_DIR"; echo "✘ 첫 잔액 로그 ($(cat "$RUN_LOG"))"; exit 1; }
    : >"$RUN_LOG"; points_balance_sync || { rm -rf "$STATE_DIR"; exit 1; }
    grep -q 'POINTS_BALANCE' "$RUN_LOG" && { rm -rf "$STATE_DIR"; echo "✘ 같은 잔액을 또 기록"; exit 1; }
    UI_TABLE=$(printf '%s\n' $'C\t13,059\t\t[1040,160][1270,280]' $'C\t매일 광고 시청하기(13/40회)\t\t[80,1620][1000,1720]')
    points_balance_sync || { rm -rf "$STATE_DIR"; exit 1; }
    grep -q 'POINTS_BALANCE bal=13059 unit=P src=top_pill delta=+90' "$RUN_LOG" || { rm -rf "$STATE_DIR"; echo "✘ 변경 잔액·delta 로그 ($(cat "$RUN_LOG"))"; exit 1; }
    rm -rf "$STATE_DIR"; exit 0 )
  [ $? -eq 0 ] && echo "✔ 포인트 잔액 로그·일일 delta (최초·변화만 기록)" || { echo "✘ 포인트 잔액 로그·delta"; fail=1; }

  # 4) 화면 크기 파싱
  local o="Physical size: 1440x3120"
  local ov
  ov=$(printf '%s' "$o" | sed -n 's/.*Physical size: *\([0-9][0-9]*\)x\([0-9][0-9]*\).*/\1 \2/p' | head -1)
  [ "$ov" = "1440 3120" ] && echo "✔ wm size 파싱" || { echo "✘ wm size 파싱"; fail=1; }

  # 5) 락 동작
  ( STATE_DIR=$(mktemp -d); LOCK_DIR="$STATE_DIR/lock"
    mkdir -p "$STATE_DIR"
    if mkdir "$LOCK_DIR" 2>/dev/null; then echo $$ >"$LOCK_DIR/pid"; else echo "fail-mkdir"; exit 1; fi
    if mkdir "$LOCK_DIR" 2>/dev/null; then echo "✘ 락 중복 허용"; exit 1; fi
    rm -rf "$STATE_DIR"; echo "✔ 단일 실행 락" )
  [ $? -ne 0 ] && fail=1

  # 6) 중복 프로세스 판별 (자기 자신은 매칭, 1번 프로세스는 아님)
  if is_our_proc $$; then echo "✔ is_our_proc (자기 자신 인식)"; else echo "✘ is_our_proc (자기 자신 못 찾음)"; fail=1; fi
  if is_our_proc 1; then echo "✘ is_our_proc 오탐"; fail=1; else echo "✔ is_our_proc (타 프로세스 제외)"; fi

  # 7) Firebase (네트워크 있을 때)
  if command -v curl >/dev/null 2>&1; then
    if [ "$FB_ON" = "1" ] && fb_login; then
      echo "✔ 비서실 로그인"
      if [ -r "$FB_TOKEN_FILE" ] && [ -n "$FB_C_REFRESH" ]; then
        fb_cache_drop_id
        if [ "$FB_ON" = "1" ] && fb_login; then
          echo "✔ refresh_token 갱신 (비밀번호 로그인 없이)"
        else
          echo "✘ refresh_token 갱신"; fail=1
        fi
      else
        echo "△ refresh_token 없음 — 캐시 파일 확인"
      fi
      if [ "$FB_ON" = "1" ] && fb_send "SELFTEST $APP_VER $(date '+%H:%M:%S')"; then
        echo "✔ 로그 전송"
      else
        echo "△ 로그 전송 실패(네트워크?)"; fail=1
      fi
    else
      echo "△ 로그인 실패(네트워크?)"
    fi
  fi

  # 7b) 토큰 캐시 판독 (오프라인)
  ( tmpd=$(mktemp -d) || exit 1
    FB_TOKEN_FILE="$tmpd/fb_token.json"
    tn=$(now_s)
    fb_cache_write "TESTTOKEN" "REFRESHTOK" $(( tn + 3600 ))
    FB_TOKEN=""; FB_TOKEN_TS=0; FB_C_ID=""; FB_C_REFRESH=""; FB_C_EXP=0
    fb_cache_read && fb_token_use "$FB_C_ID" || { rm -rf "$tmpd"; exit 1; }
    [ "$FB_TOKEN" = "TESTTOKEN" ] && [ "$FB_C_REFRESH" = "REFRESHTOK" ] || { rm -rf "$tmpd"; exit 1; }
    FB_TOKEN=""; FB_C_ID=""; FB_C_EXP=0
    fb_cache_write "TESTTOKEN" "REFRESHTOK" $(( tn - 10 ))
    fb_cache_read && fb_token_use "$FB_C_ID" && { rm -rf "$tmpd"; exit 1; }
    rm -rf "$tmpd"; exit 0 )
  [ $? -eq 0 ] && echo "✔ 토큰 캐시 재사용/만료 판정" || { echo "✘ 토큰 캐시 재사용/만료 판정"; fail=1; }

  # 8) 무선 ADB 주소 처리 (127.0.0.1 고정 문제)
  valid_ipv4 192.168.0.12 && echo "✔ Wi-Fi IPv4 인식" || { echo "✘ Wi-Fi IPv4 인식"; fail=1; }
  if valid_ipv4 127.0.0.1; then echo "✘ 루프백 제외"; fail=1; else echo "✔ 루프백 제외"; fi
  if valid_ipv4 "abc"; then echo "✘ 잘못된 IP 거름"; fail=1; else echo "✔ 잘못된 IP 거름"; fi
  local md
  md=$(printf 'List of discovered mdns services\nadb-A1B2C3._adb-tls-connect._tcp.\t192.168.0.12:37123\n' \
    | parse_mdns_addr "_adb-tls-connect._tcp")
  [ "$md" = "192.168.0.12 37123" ] && echo "✔ mDNS 연결주소 파싱 ($md)" || { echo "✘ mDNS 연결주소 파싱 ($md)"; fail=1; }
  md=$(printf 'adb-X9._adb-tls-pairing._tcp.\t192.168.0.12:41234\n' \
    | parse_mdns_addr "_adb-tls-pairing._tcp")
  [ "$md" = "192.168.0.12 41234" ] && echo "✔ mDNS 페어링주소 파싱" || { echo "✘ mDNS 페어링주소 파싱 ($md)"; fail=1; }
  md=$(printf 'adb-Y._adb-tls-connect._tcp.\t192.168.0.12:37123\n' | parse_mdns_addr "_adb-tls-pairing._tcp")
  [ -z "$md" ] && echo "✔ 다른 서비스 제외" || { echo "✘ 다른 서비스 제외"; fail=1; }
  case "$ADB_HOST" in
    ''|*[!0-9.]*) echo "✘ ADB_HOST 결정 ($ADB_HOST)"; fail=1 ;;
    *) echo "✔ ADB_HOST=$ADB_HOST (${ADB_HOST_SRC:-?})" ;;
  esac

  # 8b) 일일 상태 저장/복원 + PIL 합성 화면 판정 테스트
  ( STATE_DIR=$(mktemp -d)
    touch "$STATE_DIR/ad_fix_v4"
    CHECKIN_DONE=1; RESERVE_DONE=1; REWARDS_TODAY=6; ADS_TODAY=15; save_daily
    CHECKIN_DONE=0; RESERVE_DONE=0; REWARDS_TODAY=0; ADS_TODAY=0; DAILY_DATE=""; load_daily
    [ "$CHECKIN_DONE" = "1" ] && [ "$RESERVE_DONE" = "1" ] && [ "$REWARDS_TODAY" = "6" ] && [ "$ADS_TODAY" = "15" ] && echo "✔ 일일 상태 저장/복원" || { echo "✘ 일일 상태 저장/복원"; exit 1; }
    if python3 -c "import PIL" 2>/dev/null; then
      python3 - "$STATE_DIR/t_rew.png" "$STATE_DIR/t_mod.png" "$STATE_DIR/t_ad.png" "$STATE_DIR/t_shade.png" "$STATE_DIR/t_kcp.png" <<'PY'
import sys
from PIL import Image, ImageDraw
w, h = 720, 1560
# 1) 리워드 메인: 슬롯1 회색(300), 슬롯2 주황(500), 슬롯3 주황(700), 슬롯4 주황(900), 배너(1050)
im = Image.new("RGB", (w, h), (245, 245, 245))
d = ImageDraw.Draw(im)
d.rectangle([int(w*0.76), 280, int(w*0.88), 320], fill=(205, 205, 205))
for cy in (500, 700, 900):
    d.rectangle([int(w*0.76), cy-20, int(w*0.88), cy+20], fill=(250, 90, 20))
d.rectangle([20, 1050, w-20, 1220], fill=(40, 195, 235))
im.save(sys.argv[1])
# 2) 모달 팝업
im2 = Image.new("RGB", (w, h), (40, 40, 40))
d2 = ImageDraw.Draw(im2)
d2.rectangle([100, 500, 620, 1050], fill=(255, 255, 255))
im2.save(sys.argv[2])
# 3) 광고 화면 + 우상단 X 버튼
im3 = Image.new("RGB", (w, h), (20, 20, 20))
d3 = ImageDraw.Draw(im3)
d3.ellipse([int(w*0.88), int(h*0.04), int(w*0.94), int(h*0.08)], fill=(240, 240, 240))
im3.save(sys.argv[3])
# 4) 알림창(퀵세팅): 폭 78~85% 열에 회색 타원 두 개, 카드(흰 띠) 없음 — 12-16 164연속 AD_NO_CARD 화면
im4 = Image.new("RGB", (w, h), (26, 22, 30))
d4 = ImageDraw.Draw(im4)
d4.rectangle([int(w*0.05), int(h*0.12), int(w*0.72), int(h*0.18)], fill=(196, 186, 180))
d4.ellipse([int(w*0.76), 260, int(w*0.88), 300], fill=(208, 205, 206))
d4.ellipse([int(w*0.76), 380, int(w*0.88), 420], fill=(208, 205, 206))
d4.rectangle([int(w*0.04), int(h*0.30), int(w*0.72), int(h*0.34)], fill=(150, 120, 110))
im4.save(sys.argv[4])
# 5) KCP 본인인증 팝업(12-17 실측 비율): 엄운 배경 + 흰 카드 + 분홍 '계속'(49.8%,54.1%) — 중심 샘플이 버튼에 걸려 MODALC=0 이 된다
im5 = Image.new("RGB", (w, h), (25, 25, 25))
d5 = ImageDraw.Draw(im5)
d5.rectangle([int(w*0.159), int(h*0.364), int(w*0.838), int(h*0.635)], fill=(255, 255, 255))
d5.rectangle([int(w*0.207), int(h*0.515), int(w*0.789), int(h*0.568)], fill=(254, 43, 86))
im5.save(sys.argv[5])
PY
      local r1 r2 r3
      r1=$(_analyze_png_py "$STATE_DIR/t_rew.png")
      r2=$(_analyze_png_py "$STATE_DIR/t_mod.png")
      r3=$(_analyze_png_py "$STATE_DIR/t_ad.png")
      echo "$r1" | grep -q 'KIND=REWARD_MAIN' && echo "$r1" | grep -qE 'SLOTS=30[01]:G,50[01]:O,70[01]:O,90[01]:O' && echo "✔ PIL 리워드 4슬롯(회색+주황) 판정" || { echo "✘ PIL 리워드 판정 ($r1)"; exit 1; }
      echo "$r2" | grep -q 'KIND=POPUP_MODAL' && echo "✔ PIL 모달 팝업 판정" || { echo "✘ PIL 모달 판정 ($r2)"; exit 1; }
      echo "$r3" | grep -q 'KIND=AD_OR_SUB' && ! echo "$r3" | grep -q 'CLOSE=none' && echo "✔ PIL 광고 X 좌표 탐지" || { echo "✘ PIL 광고 X 탐지 ($r3)"; exit 1; }
      # 알림창: KIND=REWARD_SCROLL 오인은 그대로 재현되지만, 카드가 없으므로 리워드 페이지로 인정하지 않아야 한다
      local r4
      r4=$(_analyze_png_py "$STATE_DIR/t_shade.png")
      echo "$r4" | grep -q 'KIND=REWARD_SCROLL' && echo "$r4" | grep -q 'CARDS=none' \
        && echo "✔ 알림창 화면 재현(KIND=REWARD_SCROLL, CARDS=none)" || { echo "✘ 알림창 화면 재현 ($r4)"; exit 1; }
      if scan_is_reward_page "$r4"; then echo "✘ 알림창 화면을 리워드 페이지로 오인"; exit 1; else echo "✔ 알림창 화면(카드 없는 회색 슬롯) 리워드 오인 차단"; fi
      if scan_is_reward_page "$r1"; then echo "✔ 실제 리워드 페이지는 통과"; else echo "✘ 실제 리워드 페이지를 막음 ($r1)"; exit 1; fi
      # 12-17 KCP 본인인증 팝업: MODALC=0(KIND=AD_OR_SUB) 이어도 KCP=1 로 잡혀야 한다
      local r5
      r5=$(_analyze_png_py "$STATE_DIR/t_kcp.png")
      echo "$r5" | grep -q 'KCP=1' && echo "$r5" | grep -q 'MODALC=0' && echo "✔ PIL KCP 본인인증 팝업 판정(KCP=1, MODALC=0)" || { echo "✘ PIL KCP 판정 ($r5)"; exit 1; }
      echo "$r2" | grep -q 'KCP=1' && { echo "✘ 일반 모달을 KCP로 오인 ($r2)"; exit 1; } || echo "✔ 일반 모달은 KCP=0"
      python3 - "$STATE_DIR/t_kcp.png" "$STATE_DIR/t_kcp.raw" <<'PY'
import struct, sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGBA")
with open(sys.argv[2], "wb") as f:
    f.write(struct.pack("<III", im.width, im.height, 1))
    f.write(im.tobytes())
PY
      local rk_raw
      rk_raw=$(_analyze_raw_py "$STATE_DIR/t_kcp.raw")
      echo "$rk_raw" | grep -q 'KCP=1' && echo "✔ 순수 Python(.raw) KCP 판정" || { echo "✘ 순수 Python(.raw) KCP 판정 ($rk_raw)"; exit 1; }
      [ "$(scan_kcp "$rk_raw")" = "1" ] && [ "$(scan_kcp "$r1")" = "0" ] && echo "✔ scan_kcp 판독" || { echo "✘ scan_kcp 판독"; exit 1; }
      python3 - "$STATE_DIR/t_rew.png" "$STATE_DIR/t_rew.raw" <<'PY'
import struct, sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGBA")
with open(sys.argv[2], "wb") as f:
    f.write(struct.pack("<III", im.width, im.height, 1))
    f.write(im.tobytes())
PY
      local r_raw
      r_raw=$(_analyze_raw_py "$STATE_DIR/t_rew.raw")
      echo "$r_raw" | grep -q 'KIND=REWARD_MAIN' && echo "$r_raw" | grep -qE 'SLOTS=30[01]:G,50[01]:O,70[01]:O,90[01]:O' && echo "✔ 순수 Python(.raw) 리워드 판정" || { echo "✘ 순수 Python(.raw) 판정 ($r_raw)"; exit 1; }
    fi
    rm -rf "$STATE_DIR" )
  [ $? -ne 0 ] && fail=1

  # 0101a: BLIND_SCAN_FAIL 복구 — 피드 상단 검색 돋보기(ADX 1342,224)를 광고 ×로 오인하지 않고,
  #   메인 액티비티에서 back 으로 앱을 나가지 않으며, 3연속이면 쿨다운으로 탈출한다.
  #   (01-01 실측: 피드 스캔 hash 1f72af02a43b — 라이브 캡처 12:25:49 PNG 와 같은 화면)
  local s_feed s_feed2 s_ad s_sub s_rew a_main a_ad a_sub a_empty s_rmain
  s_feed='KIND=AD_OR_SUB W=1440 H=3120 BANNER=-1 SLOTS=none BTNS= GRAYS=none CARDS=none GBOX=none IMGC=none HASH=1f72af02a43b CLOSE=1301,111 CLOSE_C=none ADX=1342,224 ADBAR=1 MODALC=0 DOTCHK=0 BTNBLK=1 KCP=0'
  s_feed2='KIND=AD_OR_SUB W=1440 H=3120 BANNER=-1 SLOTS=none BTNS= GRAYS=none CARDS=none GBOX=none IMGC=none HASH=66c44f9ab7c9 CLOSE=1301,111 CLOSE_C=none ADX=1342,224 ADBAR=1 MODALC=0 DOTCHK=0 BTNBLK=1 KCP=0'
  s_ad='KIND=AD_OR_SUB W=1440 H=3120 BANNER=-1 SLOTS=none BTNS= GRAYS=none CARDS=none GBOX=none IMGC=none HASH=aa CLOSE=1330,110 CLOSE_C=none ADX=1332,228 ADBAR=1 MODALC=0 DOTCHK=0 BTNBLK=0 KCP=0'
  s_sub='KIND=AD_OR_SUB W=1440 H=3120 BANNER=-1 SLOTS=none BTNS= GRAYS=none CARDS=none GBOX=none IMGC=none HASH=bb CLOSE=1301,112 CLOSE_C=none ADX=none ADBAR=0 MODALC=0 DOTCHK=1 BTNBLK=1 KCP=0'
  s_rew='KIND=REWARD_MAIN W=1440 H=3120 BANNER=1968 SLOTS=670:O,1800:O,2560:O BTNS=670,1800,2560 GRAYS=none CARDS=312:426,588:1071,1233:1557,1719:2316 GBOX=none IMGC=1719:2316 HASH=cc CLOSE=none CLOSE_C=none ADX=none ADBAR=0 MODALC=0 DOTCHK=0 BTNBLK=0 KCP=0'
  a_main='com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.main.MainActivity'
  a_ad='com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.rich.reward.ui.RewardAdActivity'
  a_sub='com.ss.android.ugc.tiktok.lite/com.ss.android.ugc.aweme.series.innerfeed.activity.SeriesInnerFeedActivity'
  a_empty=''
  if blind_is_feed_scan "$s_feed" "$a_main" && blind_is_feed_scan "$s_feed2" "$a_main"; then
    echo "✔ 피드 스캔(검색 돋보기 ADX 1342,224) = 피드로 판별"; else echo "✘ 피드 스캔 판별 실패"; fail=1; fi
  if blind_is_feed_scan "$s_ad" "$a_ad"; then echo "✘ 진짜 광고 화면을 피드로 오인"; fail=1; else echo "✔ 광고 화면(RewardAdActivity)은 피드 아님"; fi
  if blind_is_feed_scan "$s_sub" "$a_sub" || blind_is_feed_scan "$s_rew" "$a_main" || blind_is_feed_scan "$s_feed" "$a_empty"; then
    echo "✘ 서브/리워드/액티비티 미판독 화면을 피드로 오인"; fail=1; else echo "✔ 서브·리워드·미판독 화면은 피드 아님"; fi
  if [ "$(blind_scan_action "$s_feed" "$a_main" 0)" = "feed" ] && [ "$(blind_scan_action "$s_ad" "$a_ad" 0)" = "adclose" ] \
     && [ "$(blind_scan_action "$s_sub" "$a_sub" 0)" = "back" ] && [ "$(blind_scan_action "$s_sub" "$a_sub" 1)" = "search" ] \
     && [ "$(blind_scan_action "$s_rew" "$a_main" 0)" = "none" ] && [ "$(blind_scan_action "$s_feed" "$a_main" 1)" = "search" ] \
     && [ "$(blind_scan_action "$s_sub" "$a_main" 0)" = "feed" ]; then
    echo "✔ blind_scan_action 분류 (피드=feed · 광고=adclose · 서브=back · 검색=search · 리워드=none)"; else
    echo "✘ blind_scan_action 분류 ($(blind_scan_action "$s_feed" "$a_main" 0)/$(blind_scan_action "$s_ad" "$a_ad" 0)/$(blind_scan_action "$s_sub" "$a_sub" 0)/$(blind_scan_action "$s_sub" "$a_main" 0))"; fail=1; fi
  ( _td=$(mktemp -d); STATE_DIR="$_td"; BLIND_BSF_MAX=3
    blind_bsf_bump; _r1=$?; _n1=$BLIND_BSF_N
    blind_bsf_bump; _r2=$?; _n2=$BLIND_BSF_N
    blind_bsf_bump; _r3=$?; _n3=$BLIND_BSF_N
    _after=$(cat "$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || echo x)
    blind_bsf_bump; _r4=$?; _n4=$BLIND_BSF_N
    blind_bsf_reset; _after2=$(cat "$STATE_DIR/blind_scan_fail_streak" 2>/dev/null || echo x)
    rm -rf "$_td"
    [ "$_r1$_r2$_r3$_r4" = "0010" ] && [ "$_n1$_n2$_n3$_n4" = "1231" ] && [ "$_after" = "0" ] && [ "$_after2" = "0" ] \
      && echo "✔ BLIND_SCAN_FAIL 연속 3회 → 쿨다운 탈출 · 횟수 누적 · 리셋" \
      || { echo "✘ blind_bsf_bump ($_r1$_r2$_r3$_r4 / $_n1$_n2$_n3$_n4 / $_after/$_after2)"; exit 1; } )
  [ $? -ne 0 ] && fail=1
  # find_ad_card_pill: 스캔 도중 리워드 페이지를 벗어나면(피드 스캔) 더 스크롤하지 않고 즉시 중단
  ( _td=$(mktemp -d); STATE_DIR="$_td"; W=1440; H=3120; _sw=0
    swipe() { _sw=$((_sw+1)); return 0; }; sleep() { :; }
    rewards_scroll_top() { _sw=$((_sw+1)); }
    analyze_screen() { local n; n=$(cat "$STATE_DIR/seq" 2>/dev/null || echo 0); n=$((n+1)); printf '%s' "$n" >"$STATE_DIR/seq"; if [ "$n" -eq 1 ]; then printf '%s\n' "$s_rew"; else printf '%s\n' "$s_feed"; fi; }
    find_ad_card_pill 20 >/dev/null 2>&1; _rc=$?
    rm -f "$STATE_DIR/seq"
    analyze_screen() { printf '%s\n' "$s_feed"; }
    _sw0=$_sw; find_ad_card_pill 20 >/dev/null 2>&1; _rc0=$?; _sw0=$((_sw - _sw0))
    rm -rf "$_td"
    [ "$_rc" = "1" ] && [ "$_sw" = "1" ] && [ "$_rc0" = "1" ] && [ "$_sw0" = "0" ] \
      && echo "✔ find_ad_card_pill — 리워드 페이지를 벗어나면 스크롤 중단(피드 스캔 시 스와이프 0)" \
      || { echo "✘ find_ad_card_pill 조기 중단 (rc=$_rc sw=$_sw rc0=$_rc0 sw0=$_sw0)"; exit 1; } )
  [ $? -ne 0 ] && fail=1
  # close_popups(블라인드): 메인 피드에서는 back 금지(홈 이탈→PT_TAB_RELAUNCH 방지), 서브 화면에서는 back 으로 탈출
  ( _td=$(mktemp -d); STATE_DIR="$_td"; UI_OK=0; _bk=0; back() { _bk=$((_bk+1)); }; sleep() { :; }
    analyze_screen() { printf '%s\n' "$s_feed"; }; fg_act() { printf '%s\n' "$a_main"; }
    close_popups >/dev/null 2>&1; close_popups >/dev/null 2>&1; _b1=$_bk
    _bk=0; analyze_screen() { printf '%s\n' "$s_sub"; }; fg_act() { printf '%s\n' "$a_sub"; }
    close_popups >/dev/null 2>&1; _b2=$_bk
    rm -rf "$_td"
    [ "$_b1" = "0" ] && [ "$_b2" = "2" ] \
      && echo "✔ close_popups(블라인드) — 메인 피드 back 금지 · 서브 화면 back 2회" \
      || { echo "✘ close_popups 블라인드 (feed back=$_b1 sub back=$_b2)"; exit 1; } )
  [ $? -ne 0 ] && fail=1

  # 9) 문법
  if bash -n "$SCRIPT_PATH" 2>/dev/null; then echo "✔ bash 문법"; else echo "✘ bash 문법"; fail=1; fi

  echo "── 결과: $([ $fail -eq 0 ] && echo PASS || echo "FAIL($fail)") ──"
  return $fail
}

usage() {
  sed -n '/^#  사용법 요약/,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'
}

# ---------------------------------------------------------------- 진입점
main() {
  local cmd="${1:-}"; shift 2>/dev/null || true
  case "$cmd" in
    setup)     cmd_setup "$@" ;;
    connect)   cmd_connect "$@" ;;
    pair)      cmd_pair "$@" ;;
    host|addr|ip) cmd_host ;;
    act)       resolve_activity ;;
    dump)      wm_size; ui_refresh && { echo "${W}x${H}"; ui_texts; echo; ui_sig; } || echo "dump 실패" ;;
    probe)     cmd_probe "$@" ;;
    start)     cmd_start "$@" ;;
    run)       cmd_start "$@" ;;
    once)      cmd_once "$@" ;;
    bg)        cmd_bg ;;
    stop)      cmd_stop ;;
    status|st) cmd_status ;;
    logs)      cmd_logs "${1:-30}" ;;
    restore)   cmd_restore "${1:-0}" ;;
    selftest)  cmd_selftest ;;
    version|-v|--version) echo "$APP_VER" ;;
    ""|-h|--help|help) usage ;;
    *) echo "알 수 없는 명령: $cmd"; echo; usage; exit 1 ;;
  esac
}

main "$@"
