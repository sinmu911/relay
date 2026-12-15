// office/index.html 의 '한도 자동 비활성' 로직을 실제 파일에서 그대로 뽑아 검사한다.
// 실행: node office/quota-auto-offline.test.mjs   (node 18+)
//   index.html 을 직접 읽어 '한도 자동 비활성' 로직만 뽑아 검사한다(브라우저·네트워크 없음).
import fs from "node:fs";
import path0 from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = path0.dirname(fileURLToPath(import.meta.url));
const path = process.argv[2] || path0.join(here, "index.html");
const html = fs.readFileSync(path, "utf8");

const numOfSrc = html.match(/function numOf\(v\) \{[\s\S]*?\n\}/)[0];
const quotaSrc = (() => {
  const start = html.indexOf("const QUOTA_SEAT_KEYS");
  const end = html.indexOf("function renderStatus(val) {");
  if (start < 0 || end < 0 || end <= start) throw new Error("quota 블록을 찾지 못함");
  return html.slice(start, end);
})();

let pass = 0;
const fails = [];
function check(name, cond, detail) {
  if (cond) { pass++; console.log("PASS " + name); }
  else { fails.push(name); console.log("FAIL " + name + (detail === undefined ? "" : " | " + JSON.stringify(detail))); }
}

/* 좌석 상태 표(t key → /status state) */
let STATE = { gemini: "online", claude: "online", codex: "online" };
function statusOf(t) { return { state: STATE[t.key] || "unknown", node: {}, ts: Date.now(), from: t.key, label: "" }; }

/* 가짜 멘션 칩 */
function makeChip(name) {
  return {
    dataset: { name },
    classList: { set: new Set(), toggle(c, on) { if (on) this.set.add(c); else this.set.delete(c); }, contains(c) { return this.set.has(c); } },
    disabled: false,
    attrs: {},
    title: "",
    setAttribute(k, v) { this.attrs[k] = v; },
    removeAttribute(k) { delete this.attrs[k]; if (k === "title") this.title = ""; }
  };
}
const chipGemini = makeChip("제미나이");
const chipClaude = makeChip("클로드");
const chipAll = makeChip("전체");
const chipsEl = { querySelectorAll: () => [chipGemini, chipClaude, chipAll] };

const ctx = {
  lastUsageVal: null,
  lastStatusVal: {},
  numOf: null,
  chipsEl,
  NAME_TO_KEY: { 제미나이: "gemini", 클로드: "claude", 전체: undefined },
  M: { gemini: { key: "gemini", name: "제미나이" }, claude: { key: "claude", name: "클로드" } },
  statusOf,
  console
};
vm.createContext(ctx);
vm.runInContext(numOfSrc + "\n" + quotaSrc, ctx);

const { usageQuotaOut, seatQuota, applyQuotaChips } = ctx;

/* 1) 사용량 0% 판정 */
ctx.lastUsageVal = { gemini: { weekly_pct: 0, remaining_pct: 0, session_pct: 100 },
                     claude: { session_pct: 100, weekly_pct: 91 },
                     claude_blog: { session_pct: 100, weekly_pct: 91 },
                     codex: { weekly_pct: 98, remaining_pct: 98 },
                     gpt: { weekly_pct: 98, remaining_pct: 98 } };
check("제미나이 주간 0% → 한도 소진 판정", usageQuotaOut({ key: "gemini" }) === true);
check("클로드 100/91 → 정상 판정", usageQuotaOut({ key: "claude" }) === false);
check("코덱스 98% → 정상 판정", usageQuotaOut({ key: "codex" }) === false);
ctx.lastUsageVal = { claude: { session_pct: 0, weekly_pct: 80 }, claude_blog: { session_pct: 0, weekly_pct: 80 } };
check("클로드 5시간 0% → 한도 소진 판정", usageQuotaOut({ key: "claude" }) === true);
ctx.lastUsageVal = {};
check("사용량 값 없음 → 판정하지 않음", usageQuotaOut({ key: "gemini" }) === false);

/* 2) 좌석 상태 결정 */
ctx.lastUsageVal = { gemini: { weekly_pct: 0, remaining_pct: 0, session_pct: 100 } };
let q = seatQuota({ key: "gemini" }, { state: "online" }, "online");
check("사용량 0 + status online → 표시 상태 limit(한도 소진)", q.out === true && q.state === "limit" && q.label === "한도 소진", q);
ctx.lastUsageVal = {};   // 사용량 값이 없을 때 status 만으로 판정
q = seatQuota({ key: "gemini" }, { state: "offline" }, "offline");
check("status offline → 배지 '오프라인'", q.out === true && q.label === "오프라인", q);
q = seatQuota({ key: "claude" }, { state: "online" }, "online");
check("정상 좌석은 비활성 아님", q.out === false && q.label === "", q);
q = seatQuota({ key: "codex" }, { state: "blocked" }, "blocked");
check("status blocked → 배지 '차단'", q.out === true && q.label === "차단", q);

/* 3) 멘션 칩 비활성 */
ctx.lastUsageVal = { gemini: { weekly_pct: 0, remaining_pct: 0, session_pct: 100 },
                     claude: { session_pct: 100, weekly_pct: 91 } };
STATE = { gemini: "offline", claude: "online" };
applyQuotaChips();
check("제미나이 칩 → disabled + quota 클래스", chipGemini.disabled === true && chipGemini.classList.contains("quota"));
check("제미나이 칩 → '한도' 표식", chipGemini.dataset.quotaLabel === "한도", chipGemini.dataset.quotaLabel);
check("제미나이 칩 → 안내 title", /지금은 대화할 수 없어요/.test(chipGemini.title), chipGemini.title);
check("제미나이 칩 → aria-label 안내", /대화할 수 없어요/.test(chipGemini.attrs["aria-label"] || ""), chipGemini.attrs);
check("클로드 칩 → 그대로 사용 가능", chipClaude.disabled === false && !chipClaude.classList.contains("quota"));
check("@전체 칩은 건드리지 않음", chipAll.disabled === false && !chipAll.classList.contains("quota"));

/* 4) 한도 회복 → 자동 복구 */
ctx.lastUsageVal = { gemini: { weekly_pct: 42, remaining_pct: 42, session_pct: 100 },
                     claude: { session_pct: 100, weekly_pct: 91 } };
STATE = { gemini: "online", claude: "online" };
applyQuotaChips();
check("회복 → 제미나이 칩 다시 사용 가능", chipGemini.disabled === false && !chipGemini.classList.contains("quota"));
check("회복 → 표식·title 제거", chipGemini.dataset.quotaLabel === undefined && chipGemini.title === "", [chipGemini.dataset, chipGemini.title]);
check("회복 → aria-label 제거", chipGemini.attrs["aria-label"] === undefined, chipGemini.attrs);

console.log("\n" + pass + "/" + (pass + fails.length) + " PASS");
process.exit(fails.length ? 1 : 0);
