// office/bridge/config.js
// 환경 변수에서 설정을 읽는다. 비밀값은 코드에 두지 않는다.
// 공개 식별자 기본값은 office/index.html에 이미 공개된 웹 설정과 같다.

export function loadConfig(env = process.env) {
  const missing = ["FIREBASE_API_KEY", "OFFICE_PASSWORD"].filter((k) => !env[k]);
  if (missing.length) {
    throw new Error(`필수 환경 변수가 없어요: ${missing.join(", ")} (.env.example 참고)`);
  }
  const num = (v, dflt) => {
    const n = Number(v);
    return Number.isFinite(n) && n > 0 ? n : dflt;
  };
  return {
    firebase: {
      apiKey: env.FIREBASE_API_KEY,
      authDomain: env.FIREBASE_AUTH_DOMAIN || "seojun-pickle-office.firebaseapp.com",
      databaseURL:
        env.FIREBASE_DATABASE_URL ||
        "https://seojun-pickle-office-default-rtdb.asia-southeast1.firebasedatabase.app",
      projectId: env.FIREBASE_PROJECT_ID || "seojun-pickle-office",
      storageBucket: env.FIREBASE_STORAGE_BUCKET || "seojun-pickle-office.firebasestorage.app",
      messagingSenderId: env.FIREBASE_MESSAGING_SENDER_ID || "148191639844",
      appId: env.FIREBASE_APP_ID || "1:148191639844:web:5e3a37fa09363c7e2c1bb1",
    },
    // 브라우저와 같은 오피스 계정. 비밀번호는 환경 변수로만 받는다.
    officeEmail: env.OFFICE_EMAIL || "office@seojun.local",
    officePassword: env.OFFICE_PASSWORD,
    // 하루 답장 예산(기본 100건). 답장 1건당 잔여 사용량 1%씩 준다.
    dailyBudget: num(env.MUSE_DAILY_BUDGET, 100),
    // rules(기본, 규칙 기반 답장) | webhook(로컬 Muse 연결, 실패 시 rules로 폴백)
    replyProvider: env.MUSE_REPLY_PROVIDER || "rules",
    replyWebhookUrl: env.MUSE_REPLY_WEBHOOK_URL || "",
    replyWebhookTimeoutMs: num(env.MUSE_REPLY_WEBHOOK_TIMEOUT_MS, 15000),
    // 런타임 상태·로그 파일. 저장소에 커밋하지 않는다(.gitignore 참고).
    stateFile: env.MUSE_BRIDGE_STATE_FILE || "./data/bridge-state.json",
    logFile: env.MUSE_BRIDGE_LOG_FILE || "./data/mentions.log",
    heartbeatIntervalMs: num(env.MUSE_BRIDGE_HEARTBEAT_MS, 60000),
    minReplyIntervalMs: num(env.MUSE_BRIDGE_MIN_REPLY_MS, 2000),
  };
}
