// office/bridge/replies.js
// 순수 로직만 모았다: Firebase 없이 테스트할 수 있다.
// 멘션 파싱 · 라우팅 · 규칙 기반 답장 · KST 날짜 계산.
//
// v1 답장은 "접수·안내" 응답이다. 초안 작성·업로드까지 자동으로 하지 않고,
// 멘션을 받아 담당을 안내하고 다음에 필요한 정보를 묻는다.
// 진짜 가을이(뮤즈)의 답장은 generateReply의 provider로 연결한다 (README 참고).

export const MUSE_MEMBERS = [
  {
    key: "gaeuli",
    agent: "gaeuli",
    name: "가을이",
    color: "#b85c8a",
    role: "뮤즈 팀장 · 업로드 전 검증 후 업로드",
    keywords: ["검증", "업로드", "올려", "팀장", "확인해", "검수"],
  },
  {
    key: "yeoreumi",
    agent: "yeoreumi",
    name: "여름이",
    color: "#c98a12",
    role: "인스타그램 담당",
    keywords: ["인스타그램", "인스타", "릴스", "피드", "스토리"],
  },
  {
    key: "yeolharu",
    agent: "yeolharu",
    name: "열하루",
    color: "#3a9e4a",
    role: "쓰레드 담당",
    keywords: ["쓰레드", "스레드", "threads"],
  },
];

export const MEMBER_BY_KEY = Object.fromEntries(MUSE_MEMBERS.map((m) => [m.key, m]));

// office/index.html의 MENTION_RE와 같은 범위: @가을이 / @여름이 / @열하루 / @전체
const MENTION_RE = /@(가을이|여름이|열하루|전체)/g;

export function parseMuseMentions(text) {
  const out = [];
  if (!text) return out;
  for (const m of String(text).matchAll(MENTION_RE)) {
    if (!out.includes(m[1])) out.push(m[1]);
  }
  return out;
}

// 어떤 멤버가 답장할지 정한다. 순서는 TEAM 순서(가을이 · 여름이 · 열하루).
// - 직접 멘션된 멤버만 답장한다.
// - @전체면 팀장 가을이가 한 번만 답장한다 (세 명이 동시에 답장해 스팸이 되지 않게).
// - 뮤즈 멘션이 없으면 아무도 답장하지 않는다.
export function routeMembers(text) {
  const mentions = parseMuseMentions(text);
  if (!mentions.length) return [];
  if (mentions.includes("전체")) return [MEMBER_BY_KEY.gaeuli];
  return MUSE_MEMBERS.filter((m) => mentions.includes(m.name));
}

export function isAgentMessage(m) {
  return !!m && m.senderType === "agent";
}

const has = (text, words) => words.some((w) => text.includes(w));

const INSTAGRAM_WORDS = MUSE_MEMBERS[1].keywords;
const THREADS_WORDS = MUSE_MEMBERS[2].keywords;

export function buildReply(member, { text = "", senderName = "서준", remainingPct = null } = {}) {
  const t = String(text);
  const who = senderName || "서준";

  if (has(t, ["사용량", "남은", "잔여", "몇 %", "몇퍼"])) {
    const pct =
      remainingPct === null || remainingPct === undefined
        ? "아직 보고 전이라 100%로 보여"
        : `${remainingPct}%`;
    return `${who}님, 내 남은 사용량은 ${pct}야. 매일 오전 9시(KST)에 초기화돼.`;
  }
  if (has(t, ["안녕", "하이", "반가워", "hello", "Hello"])) {
    return `안녕, ${who}님! ${member.name}야. ${member.role}을 맡고 있어. 뭘 도와줄까?`;
  }
  if (member.key === "yeoreumi") {
    return `인스타그램 건은 내가 담당이야, ${who}님. 사진이랑 문구, 올릴 날짜를 알려주면 준비할게. 초안은 가을이가 검증한 뒤에 업로드해.`;
  }
  if (member.key === "yeolharu") {
    return `쓰레드 건은 내가 담당이야, ${who}님. 올릴 내용이랑 날짜를 알려주면 준비할게. 가을이가 검증한 뒤에 업로드해.`;
  }
  // 가을이(팀장): 담당 라우팅 + 검증·업로드 흐름 안내
  if (has(t, INSTAGRAM_WORDS)) {
    return `인스타그램은 여름이 담당이야, ${who}님. 여름이에게 준비를 넘길게. 사진이랑 문구, 올릴 날짜를 알려줘.`;
  }
  if (has(t, THREADS_WORDS)) {
    return `쓰레드는 열하루 담당이야, ${who}님. 열하루에게 준비를 넘길게. 올릴 내용이랑 날짜를 알려줘.`;
  }
  if (has(t, ["업로드", "올려", "검증", "검수", "확인해"])) {
    return `알겠어, ${who}님. 업로드 전에 내가 직접 검증하고 올릴게. 올릴 내용이랑 어디에 올릴지(인스타그램/쓰레드) 알려줘.`;
  }
  if (has(t, ["역할", "누가", "담당", "뭐 해", "뭐해"])) {
    return `뮤즈팀은 이렇게 나눠서 일해. 나는 팀장이고 업로드 전 검증을 맡아. 여름이는 인스타그램, 열하루는 쓰레드 담당이야.`;
  }
  // 기본: 접수·안내 응답. v1은 초안 작성까지 자동으로 하지 않는다.
  return `알겠어, ${who}님. ${member.name}야, ${member.role} 담당이야. 필요한 내용을 조금 더 알려주면 그 흐름으로 준비할게.`;
}

// 답장 생성 진입점. provider.kind가 "webhook"이면 로컬 웹훅(진짜 Muse 연결)에
// 먼저 물어보고, 실패하면 규칙 기반으로 폴백한다. 기본값은 규칙 기반이다.
export async function generateReply(member, ctx, provider = {}) {
  const { kind = "rules", webhookUrl = "", timeoutMs = 15000 } = provider;
  if (kind === "webhook" && webhookUrl) {
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), timeoutMs);
      try {
        const res = await fetch(webhookUrl, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({
            member: member.key,
            name: member.name,
            role: member.role,
            text: ctx.text || "",
            sender: ctx.senderName || "서준",
            mentions: ctx.mentions || [],
            remaining_pct: ctx.remainingPct ?? null,
          }),
          signal: ctrl.signal,
        });
        if (!res.ok) throw new Error(`webhook HTTP ${res.status}`);
        const data = await res.json();
        const reply = String(data?.text ?? data?.reply ?? "").trim();
        if (!reply) throw new Error("webhook 응답에 text가 없어요");
        if (reply.length > 500) throw new Error("webhook 응답이 너무 길어요");
        return { text: reply, source: "webhook" };
      } finally {
        clearTimeout(timer);
      }
    } catch (err) {
      console.warn(`[muse-bridge] 웹훅 답장 실패, 규칙 기반으로 대신 답장해요: ${err.message}`);
    }
  }
  return { text: buildReply(member, ctx), source: "rules" };
}

// KST는 UTC+9 고정(서머타임 없음).
export function kstDateString(nowMs = Date.now()) {
  const kst = new Date(nowMs + 9 * 3600 * 1000);
  return kst.toISOString().slice(0, 10);
}

// 다음 오전 9시(KST)의 epoch ms. 09:00 KST == 00:00 UTC.
export function nextKst9amMs(nowMs = Date.now()) {
  const kst = new Date(nowMs + 9 * 3600 * 1000);
  const y = kst.getUTCFullYear();
  const mo = kst.getUTCMonth();
  const d = kst.getUTCDate();
  let next = Date.UTC(y, mo, d, 0, 0, 0);
  if (next <= nowMs) next += 24 * 3600 * 1000;
  return next;
}

// 오늘 답장 횟수 -> 잔여 %. 기본 일일 예산 100건이면 답장 1건당 1%씩 준다.
// 답장 메시지 payload — 브라우저가 보내는 형식 그대로. 원문이 속한 방(room)을 물려받아
// 답장이 그 방 안에서만 보이게 한다(방별 대화 격리). 방이 없으면(레거시) room 필드를 넣지 않는다.
export function replyPayload(member, text, inReplyTo, room) {
  const payload = {
    sender: member.name,
    senderType: "agent",
    agent: member.agent,
    text,
    mentions: [],
    status: "pending",
    ts: Date.now(),
    inReplyTo,
  };
  const r = typeof room === "string" ? room.trim() : "";
  if (r) payload.room = r;
  return payload;
}

export function remainingAfter(repliesToday, dailyBudget = 100) {
  const used = Math.max(0, Math.floor(repliesToday || 0));
  const budget = Math.max(1, Math.floor(dailyBudget || 100));
  return Math.max(0, Math.min(100, Math.round(100 - (used / budget) * 100)));
}
