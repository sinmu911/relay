// office/bridge/muse-bridge.js
// 피클 합동 비서실 뮤즈팀(가을이 · 여름이 · 열하루) 실시간 답장 브리지.
//
// 동작:
//  1. Firebase에 오피스 계정으로 로그인한다 (브라우저와 같은 계정).
//  2. messages를 onValue로 실시간 구독한다.
//  3. @가을이 / @여름이 / @열하루 멘션을 감지해 담당 멤버가 한 번만 답장한다.
//  4. status/<멤버>에 온라인 상태, usage/<멤버>에 잔여 사용량을 보고한다.
//  5. 잔여 사용량은 매일 오전 9시(KST)에 100%로 초기화한다.
//
// 안전장치:
//  - agent가 보낸 메시지에는 답장하지 않는다 (무한 루프 방지).
//  - 시작할 때 이미 있던 메시지에는 답장하지 않는다 (재시작 시 스팸 방지).
//  - 답장한 메시지 키를 로컬 상태 파일에 저장해 중복 답장을 막는다.
//  - heartbeat 노드로 다른 브리지 인스턴스가 이미 돌고 있으면 종료한다.
//  - 비밀번호·API 키는 환경 변수로만 받는다. 코드·커밋에 넣지 않는다.
//
// 실행: npm install && npm start (환경 변수는 .env.example 참고)

import { initializeApp } from "firebase/app";
import { getAuth, signInWithEmailAndPassword, signOut } from "firebase/auth";
import {
  getDatabase,
  ref,
  onValue,
  push,
  set,
  get,
  query,
  limitToLast,
} from "firebase/database";
import { promises as fs } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { loadConfig } from "./config.js";
import {
  MUSE_MEMBERS,
  MEMBER_BY_KEY,
  parseMuseMentions,
  routeMembers,
  isAgentMessage,
  generateReply,
  kstDateString,
  nextKst9amMs,
  remainingAfter,
  replyPayload,
} from "./replies.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const resolveStatePath = (p) => (path.isAbsolute(p) ? p : path.join(__dirname, p));

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function log(...args) {
  console.log(new Date().toISOString(), "[muse-bridge]", ...args);
}

async function main() {
  const cfg = loadConfig();
  const statePath = resolveStatePath(cfg.stateFile);
  const logPath = resolveStatePath(cfg.logFile);

  // ---- 로컬 상태: 답장한 메시지 키 + 오늘 답장 횟수 + 초기화 날짜 ----
  let state = { version: 1, repliedTo: [], repliesToday: {}, resetDay: "", lastSeenTs: 0 };
  try {
    const raw = await fs.readFile(statePath, "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === "object") state = { ...state, ...parsed };
  } catch {
    // 첫 실행: 상태 파일이 없다. 아래 부트스트랩에서 워터마크를 잡는다.
  }
  const repliedTo = new Set(Array.isArray(state.repliedTo) ? state.repliedTo : []);
  const repliesToday = { gaeuli: 0, yeoreumi: 0, yeolharu: 0, ...(state.repliesToday || {}) };
  let resetDay = state.resetDay || "";
  let lastSeenTs = Number(state.lastSeenTs) || 0;
  let bootstrapped = !!state.resetDay || lastSeenTs > 0;

  const saveState = async () => {
    const out = {
      version: 1,
      repliedTo: [...repliedTo].slice(-500),
      repliesToday,
      resetDay,
      lastSeenTs,
    };
    await fs.mkdir(path.dirname(statePath), { recursive: true });
    const tmp = `${statePath}.tmp-${process.pid}`;
    await fs.writeFile(tmp, JSON.stringify(out, null, 2));
    await fs.rename(tmp, statePath);
  };

  const appendMentionLog = async (entry) => {
    try {
      await fs.mkdir(path.dirname(logPath), { recursive: true });
      await fs.appendFile(logPath, `${JSON.stringify(entry)}\n`);
    } catch (err) {
      console.warn("[muse-bridge] 멘션 로그 저장 실패:", err.message);
    }
  };

  // ---- Firebase 로그인 ----
  const app = initializeApp(cfg.firebase);
  const auth = getAuth(app);
  const db = getDatabase(app);
  log(`Firebase 프로젝트에 연결해요: ${cfg.firebase.projectId}`);
  try {
    const cred = await signInWithEmailAndPassword(auth, cfg.officeEmail, cfg.officePassword);
    log(`로그인 완료: ${cfg.officeEmail} (uid: ${cred.user.uid})`);
    log("Firebase 콘솔에서 규칙이 UID 단위라면, 이 UID를 허용 목록에 넣어 주세요.");
  } catch (err) {
    console.error("[muse-bridge] 로그인 실패:", err.code || err.message);
    console.error("OFFICE_PASSWORD가 맞는지, Firebase 콘솔 > Authentication에서 이메일/비밀번호 로그인이 켜져 있는지 확인해 주세요.");
    process.exit(1);
  }

  // ---- 하루 초기화 (매일 오전 9시 KST) ----
  const ensureDay = async (nowMs = Date.now()) => {
    const today = kstDateString(nowMs);
    if (resetDay === today) return false;
    resetDay = today;
    for (const m of MUSE_MEMBERS) repliesToday[m.key] = 0;
    await saveState();
    for (const m of MUSE_MEMBERS) await writeUsage(m.key);
    log(`날짜가 바뀌었어요 (${today}). 뮤즈 잔여는 측정 불가라 숫자를 쓰지 않고 그대로 둬요.`);
    return true;
  };

  const scheduleReset = () => {
    const ms = Math.max(1000, nextKst9amMs() - Date.now());
    setTimeout(async () => {
      await ensureDay().catch((e) => console.warn("[muse-bridge] 초기화 실패:", e.message));
      scheduleReset();
    }, ms);
  };

  // ---- 상태·사용량 보고 (office/index.html이 읽는 형식과 같다) ----
  async function writeStatus(key, extra = {}) {
    const m = MEMBER_BY_KEY[key];
    await set(ref(db, `status/${key}`), {
      state: "online",
      verified: true,
      task: m.role,
      model: "muse",
      updatedAt: Date.now(),
      ...extra,
    });
  }

  async function writeUsage(key) {
    // 2026-12-13: 뮤즈 앱에는 잔여 %를 읽는 공개 API가 없어 실제 측정이 불가능하다.
    //   답장 수/일일예산으로 100%를 지어내던 것을 없애고, 화면이 '측정 불가'로 보이게 남긴다.
    await set(ref(db, `usage/${key}`), {
      remaining_pct: null,
      session_pct: null,
      reported: false,
      remaining_label: "외부 앱 자체 한도 · 측정 불가",
      updated_at: Date.now(),
      model: "muse",
    });
    return null;
  }

  // ---- 단일 인스턴스 가드 ----
  const heartbeatRef = ref(db, "bridge/muse/heartbeat");
  try {
    const snap = await get(heartbeatRef);
    const hb = snap.val();
    if (hb && hb.pid !== process.pid && Date.now() - Number(hb.updatedAt || 0) < 90_000) {
      console.error(`[muse-bridge] 다른 브리지 인스턴스가 이미 돌고 있어요 (pid ${hb.pid}, ${hb.host || "알 수 없는 호스트"}). 이 프로세스를 종료해요.`);
      process.exit(1);
    }
  } catch (err) {
    if (err.code === "PERMISSION_DENIED") {
      console.error("[muse-bridge] bridge/heartbeat를 읽을 수 없어요. Firebase 규칙을 확인해 주세요 (README 참고).");
      process.exit(1);
    }
    console.warn("[muse-bridge] heartbeat 확인 실패, 계속해요:", err.message);
  }

  const writeHeartbeat = async () => {
    try {
      await set(heartbeatRef, {
        pid: process.pid,
        host: process.env.HOSTNAME || "unknown",
        startedAt: startedAt,
        updatedAt: Date.now(),
      });
    } catch (err) {
      console.warn("[muse-bridge] heartbeat 쓰기 실패:", err.message);
    }
  };
  const startedAt = Date.now();
  await writeHeartbeat();

  const heartbeat = async () => {
    await ensureDay().catch((e) => console.warn("[muse-bridge] 초기화 실패:", e.message));
    await writeHeartbeat();
    for (const m of MUSE_MEMBERS) {
      await writeStatus(m.key).catch((e) => console.warn(`[muse-bridge] ${m.name} 상태 보고 실패:`, e.message));
    }
  };
  await heartbeat();
  const heartbeatTimer = setInterval(() => {
    heartbeat().catch((e) => console.warn("[muse-bridge] heartbeat 실패:", e.message));
  }, cfg.heartbeatIntervalMs);
  scheduleReset();

  // ---- 부트스트랩: 시작 전에 있던 메시지에는 답장하지 않는다 ----
  const seenKeys = new Set();
  const messagesRef = query(ref(db, "messages"), limitToLast(150));
  if (!bootstrapped) {
    const snap = await get(messagesRef);
    const val = snap.val() || {};
    let maxTs = 0;
    for (const [key, m] of Object.entries(val)) {
      seenKeys.add(key);
      if (m && typeof m.ts === "number" && m.ts > maxTs) maxTs = m.ts;
    }
    lastSeenTs = maxTs;
    resetDay = kstDateString();
    await saveState();
    log(`부트스트랩 완료: 기존 메시지 ${seenKeys.size}건은 답장하지 않고, 지금부터 오는 멘션에만 답장해요.`);
  } else {
    const snap = await get(messagesRef);
    const val = snap.val() || {};
    for (const key of Object.keys(val)) seenKeys.add(key);
    log(`상태 파일을 읽었어요. 워터마크 이후(${new Date(lastSeenTs).toISOString()}) 메시지만 처리해요.`);
  }

  // ---- 멘션 처리 (순서대로 한 번씩) ----
  let queue = Promise.resolve();
  const enqueue = (fn) => {
    queue = queue.then(fn).catch((err) => console.warn("[muse-bridge] 처리 실패:", err.message));
  };
  const lastReplyAt = {};

  const handleMessage = async (key, m) => {
    if (!m || typeof m !== "object" || !m.text) return;
    if (isAgentMessage(m)) return; // 다른 비서·자기 답장에는 반응하지 않는다
    if (repliedTo.has(key)) return;
    const mentions = parseMuseMentions(m.text);
    if (!mentions.length) return;
    const members = routeMembers(m.text);
    if (!members.length) return;

    const senderName = m.senderType === "user" ? "서준" : String(m.sender || "서준");
    const replies = [];
    for (const member of members) {
      const gap = Date.now() - (lastReplyAt[member.key] || 0);
      if (gap < cfg.minReplyIntervalMs) await sleep(cfg.minReplyIntervalMs - gap);
      const remaining = remainingAfter(repliesToday[member.key] || 0, cfg.dailyBudget);
      const { text: replyText, source } = await generateReply(
        member,
        { text: m.text, senderName, mentions, remainingPct: remaining },
        { kind: cfg.replyProvider, webhookUrl: cfg.replyWebhookUrl, timeoutMs: cfg.replyWebhookTimeoutMs },
      );
      // 브라우저가 보내는 형식과 같다. date 필드는 원래 형식에 없다.
      // 원문이 속한 방(room)을 물려받아 답장이 그 방 안에서만 보이게 한다(방별 대화 격리).
      const payload = replyPayload(member, replyText, key, m.room);
      const pushed = await push(ref(db, "messages"), payload);
      lastReplyAt[member.key] = Date.now();
      repliesToday[member.key] = (repliesToday[member.key] || 0) + 1;
      repliedTo.add(key);
      await writeUsage(member.key);
      await writeStatus(member.key, { bubble: replyText.slice(0, 40) });
      replies.push({ member: member.key, replyKey: pushed.key, source });
      log(`답장했어요: @${member.name} -> "${replyText.slice(0, 60)}" (${source})`);
    }
    await appendMentionLog({
      ts: Date.now(),
      msgKey: key,
      sender: senderName,
      text: m.text,
      mentions,
      replies,
    });
    await saveState();
  };

  onValue(
    messagesRef,
    (snap) => {
      const val = snap.val() || {};
      const list = Object.entries(val)
        .map(([key, m]) => ({ key, ...(m || {}) }))
        .filter((m) => typeof m.ts === "number")
        .sort((a, b) => a.ts - b.ts || String(a.key).localeCompare(String(b.key)));
      for (const m of list) {
        if (seenKeys.has(m.key)) continue;
        seenKeys.add(m.key);
        if (m.ts < lastSeenTs) continue;
        lastSeenTs = Math.max(lastSeenTs, m.ts);
        enqueue(() => handleMessage(m.key, m));
      }
      saveState().catch(() => {});
    },
    (err) => {
      console.error("[muse-bridge] messages 구독 실패:", err.code || err.message);
      console.error("Firebase 규칙에서 로그인한 계정이 messages를 읽을 수 있는지 확인해 주세요.");
    },
  );

  log("뮤즈 브리지 가동 중이에요. @가을이 / @여름이 / @열하루 멘션을 기다려요. (종료: Ctrl+C)");

  // ---- 종료: 책상을 대기 상태로 남기고 나간다 ----
  let shuttingDown = false;
  const shutdown = async () => {
    if (shuttingDown) return;
    shuttingDown = true;
    clearInterval(heartbeatTimer);
    log("브리지를 종료해요. 책상을 대기 상태로 바꿀게요.");
    for (const m of MUSE_MEMBERS) {
      try {
        await set(ref(db, `status/${m.key}`), {
          state: "idle",
          verified: true,
          task: m.role,
          model: "muse",
          updatedAt: Date.now(),
        });
      } catch {}
    }
    try {
      await signOut(auth);
    } catch {}
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

main().catch((err) => {
  console.error("[muse-bridge] 시작 실패:", err.message);
  process.exit(1);
});
