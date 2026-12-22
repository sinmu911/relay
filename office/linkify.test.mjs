// office/index.html 의 '글 속 주소 → 링크' 공통 로직을 실제 파일에서 그대로 뽑아 검사한다.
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
const { linkParts, linkifyText, safeHref } = vm.runInNewContext(
  escSrc + html.slice(start, end) + "\n;({ linkParts, linkifyText, safeHref })");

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

console.log("\n" + pass + " PASS / " + fails.length + " FAIL");
process.exit(fails.length ? 1 : 0);
