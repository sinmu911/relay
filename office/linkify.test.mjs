// office/index.html 의 '글 속 주소 → 링크', '크롬으로 열기', '결정 담당' 로직을 실제 파일에서 그대로 뽑아 검사한다.
// 실행: node office/linkify.test.mjs   (node 18+, 브라우저·네트워크 없음)
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const html = fs.readFileSync(process.argv[2] || path.join(here, "index.html"), "utf8");
const start = html.indexOf("const URL_HOST_RE"), end = html.indexOf("function teamTitle(team)");
if (start < 0 || end <= start) throw new Error("링크 블록을 찾지 못함");
const escSrc = html.match(/function esc\(s\) \{[\s\S]*?\n\}/)[0];
/* 화면 없이 돌리는 자리 — 링크를 누르는 처리기와 옮겨 간 주소만 잡아 둔다 */
const page = { onClick: null, went: "", opened: "", timer: null, blur: null };
const env = {
  URL, navigator: {},
  document: { visibilityState: "visible", addEventListener: (t, f) => { if (t === "click") page.onClick = f; }, removeEventListener() {} },
  window: { addEventListener: (t, f) => { if (t === "blur") page.blur = f; }, removeEventListener() {}, open: (u) => { page.opened = u; } },
  location: { set href(u) { page.went = u; } },
  setTimeout: (f) => { page.timer = f; }
};
const { linkParts, linkifyText, safeHref, needsChromeJump, chromeIntentUrl } = vm.runInNewContext(
  escSrc + html.slice(start, end) + "\n;({ linkParts, linkifyText, safeHref, needsChromeJump, chromeIntentUrl })", env);

let pass = 0; const fails = [];
function check(name, ok, got) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fails.push(name); console.log("FAIL " + name + " | " + JSON.stringify(got)); }
}
/* 글 → 눌러서 열릴 주소들. 조각을 이으면 언제나 원문과 같아야 한다. */
const CASES = [
  ["주소 없는 글", "오늘 업무 끝. index.html 고침", []],
  ["https", "https://naver.com", ["https://naver.com"]],
  ["http·포트", "화면은 http://127.0.0.1:8878/erp 예요", ["http://127.0.0.1:8878/erp"]],
  ["점 없는 이름", "http://macmini:8878/a", ["http://macmini:8878/a"]],
  ["대문자", "HTTPS://Naver.com/A", ["HTTPS://Naver.com/A"]],
  ["한글이 바로 붙음(도메인)", "https://naver.com에서 봄", ["https://naver.com"]],
  ["한글이 바로 붙음(co.kr)", "https://www.daum.co.kr입니다.", ["https://www.daum.co.kr"]],
  ["한글이 바로 붙음(경로)", "https://blog.naver.com/abc/2231에서 봤어요", ["https://blog.naver.com/abc/2231"]],
  ["한글이 바로 붙음(슬래시)", "https://sinmu911.github.io/relay/에서는", ["https://sinmu911.github.io/relay/"]],
  ["부탁하는 말이 붙음", "https://a.com/x1확인해주세요", ["https://a.com/x1"]],
  ["앞에 한글이 붙음", "주소는https://a.com/x", ["https://a.com/x"]],
  ["마침표", "https://a.com/x.html.", ["https://a.com/x.html"]],
  ["쉼표·물음표", "https://a.com/x, https://b.com/y?", ["https://a.com/x", "https://b.com/y"]],
  ["괄호로 감쌈", "(https://a.com/x)", ["https://a.com/x"]],
  ["괄호 뒤 조사", "(https://a.com/x)에서", ["https://a.com/x"]],
  ["괄호가 든 주소", "https://en.wikipedia.org/wiki/Seoul_(city) 참고", ["https://en.wikipedia.org/wiki/Seoul_(city)"]],
  ["괄호가 든 주소를 괄호로 감쌈", "(https://en.wikipedia.org/wiki/Seoul_(city))", ["https://en.wikipedia.org/wiki/Seoul_(city)"]],
  ["한글이 든 주소", "https://ko.wikipedia.org/wiki/서울특별시", ["https://ko.wikipedia.org/wiki/서울특별시"]],
  ["한글 검색어", "https://search.naver.com/search?query=고기국수&sm=1", ["https://search.naver.com/search?query=고기국수&sm=1"]],
  ["영문 뒤 한글 주소", "https://a.tistory.com/entry/AI이야기-2026년", ["https://a.tistory.com/entry/AI이야기-2026년"]],
  ["한글 도메인", "https://청와대.한국/main", ["https://청와대.한국/main"]],
  ["퍼센트 주소 뒤 조사", "https://a.com/%EC%84%9C에서", ["https://a.com/%EC%84%9C"]],
  ["물음표·우물정", "https://a.com/p?x=1&y=2#top", ["https://a.com/p?x=1&y=2#top"]],
  ["골뱅이 주소", "https://www.tiktok.com/@봄이 볼래", ["https://www.tiktok.com/@봄이"]],
  ["여러 개·줄바꿈", "https://a.com/1\nhttps://b.com/2 https://c.com/3", ["https://a.com/1", "https://b.com/2", "https://c.com/3"]],
  ["쉼표로 붙은 둘", "https://a.com/1,https://b.com/2", ["https://a.com/1", "https://b.com/2"]],
  ["주소 속 주소", "https://web.archive.org/web/2020/https://a.com/x", ["https://web.archive.org/web/2020/https://a.com/x"]],
  ["마크다운 링크", "[글 보기](https://a.com/x)입니다", ["https://a.com/x", "https://a.com/x"]],
  ["마크다운 이름도 주소", "[https://a.com](https://a.com)", ["https://a.com", "https://a.com"]],
  ["꺾쇠", "<https://a.com/x>", ["https://a.com/x"]],
  ["굵게", "**https://a.com/x**에서", ["https://a.com/x"]],
  ["줄 안 코드", "`https://a.com/x`", ["https://a.com/x"]],
  ["따옴표", "\"https://a.com/x\" 'https://b.com'", ["https://a.com/x", "https://b.com"]],
  ["화살표·전각 부호", "https://a.com/x→완료 https://b.com/y。", ["https://a.com/x", "https://b.com/y"]],
  ["밑줄로 끝나는 영상 주소", "https://youtu.be/aB3_dE-f_", ["https://youtu.be/aB3_dE-f_"]],
  ["javascript 는 글자", "javascript:alert(1) data:text/html,x file:///etc", []],
  ["마크다운 javascript 는 글자", "[눌러](javascript:alert(1))", []],
  ["머리만 있는 주소", "https:// 로 시작", []],
  ["아이디 위장 주소", "https://naver.com@evil.example/x", ["https://naver.com"]]
];
for (const [name, text, want] of CASES) {
  const parts = linkParts(text), got = parts.filter((p) => p.href).map((p) => p.href);
  check(name, JSON.stringify(got) === JSON.stringify(want) && parts.map((p) => p.text).join("") === text, parts);
}
const x = linkifyText("<img src=x onerror=alert(1)> https://a.com/?a=1&b=\"><script>1</script>");
check("이스케이프", !/<(img|script)/.test(x) && x.includes('href="https://a.com/?a=1&amp;b="') && x.includes('rel="noopener noreferrer"'), x);
check("주소 칸은 http/https 만", safeHref(" https://a.com/x ") === "https://a.com/x" && ["javascript:alert(1)", "java\nscript:x", "//a.com", "", null].every((u) => safeHref(u) === ""));
const t0 = Date.now();
for (const s of ["https://" + "a.".repeat(20000), "https://a.com/" + "(".repeat(20000), "[".repeat(20000) + "https://a.com)", "https://a.com/" + "가.".repeat(20000), "https://".repeat(5000)])
  if (linkParts(s).map((p) => p.text).join("") !== s) fails.push("긴 글 원문 보존");
check("이상하게 긴 글도 빠르게(1초 안)", Date.now() - t0 < 1000, Date.now() - t0);

/* ---- 안드로이드에서 크롬 앱으로 열기 ---- */
const A = "Mozilla/5.0 (Linux; Android 14; SM-S921N) AppleWebKit/537.36 (KHTML, like Gecko) ";
const brand = (...b) => ({ brands: b.map((x) => ({ brand: x })) });
const NAVS = [
  ["크롬 앱", A + "Chrome/143.0.0.0 Mobile Safari/537.36", brand("Google Chrome", "Chromium"), false],
  ["삼성 인터넷", A + "SamsungBrowser/28.0 Chrome/130.0.0.0 Mobile Safari/537.36", brand("Samsung Internet", "Chromium"), true],
  ["카카오톡", A + "Version/4.0 Chrome/143.0.0.0 Mobile Safari/537.36;KAKAOTALK 2511000", brand("Android WebView"), true],
  ["네이버 앱", A + "Version/4.0 Chrome/143.0.0.0 Mobile Safari/537.36 NAVER(inapp; search; 2000; 12.0)", undefined, true],
  ["엣지", A + "Chrome/143.0.0.0 Mobile Safari/537.36 EdgA/143.0", brand("Microsoft Edge"), true],
  ["브레이브", A + "Chrome/143.0.0.0 Mobile Safari/537.36", brand("Brave", "Chromium"), true],
  ["파이어폭스", "Mozilla/5.0 (Android 14; Mobile; rv:140.0) Gecko/140.0 Firefox/140.0", undefined, true],
  ["모르는 앱 안 화면", A.replace("SM-S921N", "SM-S921N; wv") + "Version/4.0 Chrome/143.0.0.0 Mobile Safari/537.36", brand("Android WebView"), false],
  ["맥 크롬", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/143.0.0.0 Safari/537.36", brand("Google Chrome"), false],
  ["윈도우 엣지", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/143.0.0.0 Safari/537.36 Edg/143.0", brand("Microsoft Edge"), false],
  ["아이폰 카카오톡", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 KAKAOTALK 25.1", undefined, false]
];
for (const [name, userAgent, userAgentData, want] of NAVS)
  check("크롬 지정 " + (want ? "함" : "안 함") + " — " + name, needsChromeJump({ userAgent, userAgentData }) === want);
/* 안드로이드가 읽는 방식 그대로(마지막 # 뒤만 지시로 읽는다) 풀어서 원래 주소로 돌아오는지 본다 */
function readIntent(uri) {
  const i = uri.lastIndexOf("#"), f = {};
  for (const kv of uri.slice(i + 1).split(";").slice(1, -1)) { const j = kv.indexOf("="); f[kv.slice(0, j)] = decodeURIComponent(kv.slice(j + 1)); }
  return { url: f.scheme + ":" + uri.slice(7, i), pkg: f.package, back: f["S.browser_fallback_url"], end: uri.endsWith(";end") };
}
for (const u of ["https://a.com/x?a=1&b=2#top", "http://127.0.0.1:8878/erp", "https://ko.wikipedia.org/wiki/서울특별시?q=고기 국수#맛집",
  "https://a.com/;x=1;end?y=%23#", "https://a.com/#Intent;scheme=tel;package=evil.app;end", "https://청와대.한국/a", "https://a.com"]) {
  const r = readIntent(chromeIntentUrl(u)), w = new URL(u).href;
  check("크롬 지정 주소 " + u, r.url === w && r.back === w && r.pkg === "com.android.chrome" && r.end, r);
}
/* 누르기 */
function press(nav, href, extra) {
  Object.assign(page, { went: "", opened: "", timer: null, blur: null }); env.navigator.userAgent = nav[1]; env.navigator.userAgentData = nav[2];
  let stopped = false;
  page.onClick(Object.assign({ button: 0, target: { closest: () => (href ? { href } : null) }, preventDefault() { stopped = true; } }, extra));
  return stopped;
}
check("삼성에서 누르면 크롬으로", press(NAVS[1], "https://a.com/x") && page.went.startsWith("intent://a.com/x#Intent;"), page.went);
page.blur(); page.timer(); check("크롬으로 넘어갔으면 새 창을 또 열지 않음", page.opened === "");
press(NAVS[1], "https://a.com/x"); page.timer(); check("앱이 무시하면 원래 주소를 새 창으로", page.opened === "https://a.com/x");
check("크롬·PC 는 원래대로", !press(NAVS[0], "https://a.com/x") && !press(NAVS[8], "https://a.com/x") && page.went === "");
check("http 아닌 주소·링크 밖은 건드리지 않음", !press(NAVS[1], "javascript:alert(1)") && !press(NAVS[1], "") && page.went === "");

/* ---- 결정 담당 ---- */
const decSrc = html.match(/function decisionItemHTML\(d\) \{[\s\S]*?\n\}/)[0];
const nameSrc = html.match(/const NAME_TO_KEY = \{[\s\S]*?\n\};/)[0];
const decision = vm.runInNewContext(escSrc + nameSrc + `
const M = { claude: { name: "클로드", color: "#123456" } }, currentRoom = "main", ROOM_MAP = {};
const decisionRoom = () => "main", linkifyText = esc;` + decSrc + "\n;decisionItemHTML");
for (const [owner, want] of [["서준", "서준"], ["가을이", "가을이"], ["열하루", "열하루"], ["클로드", "클로드"], ["claude", "클로드"], ["Claude", "클로드"], ["", "미지정"], ["처음 보는 사람", "처음 보는 사람"]]) {
  let got = ""; try { got = decision({ id: "1", title: "t", owner }).match(/dec-owner"[^>]*>([^<]*)</)[1]; } catch (e) { got = String(e); }
  check("결정 담당 " + (owner || "빈칸"), got === want, got);
}

console.log("\n" + pass + " PASS / " + fails.length + " FAIL");
process.exit(fails.length ? 1 : 0);
