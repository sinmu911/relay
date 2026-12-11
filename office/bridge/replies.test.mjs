// office/bridge/replies.test.mjs
// 실행: npm test (Firebase 없이, 순수 로직만 검증한다)
import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import {
  parseMuseMentions,
  routeMembers,
  buildReply,
  generateReply,
  kstDateString,
  nextKst9amMs,
  remainingAfter,
  replyPayload,
} from "./replies.js";

test("멘션 파싱: @가을이/@여름이/@열하루/@전체만 잡는다", () => {
  assert.deepEqual(parseMuseMentions("@가을이 안녕"), ["가을이"]);
  assert.deepEqual(parseMuseMentions("@여름이 @열하루 같이 봐줘"), ["여름이", "열하루"]);
  assert.deepEqual(parseMuseMentions("@가을이 @가을이"), ["가을이"]);
  assert.deepEqual(parseMuseMentions("그냥 안녕"), []);
  assert.deepEqual(parseMuseMentions("@전체 공지야"), ["전체"]);
  assert.deepEqual(parseMuseMentions("@클로드 비서실장 봐줘"), []);
});

test("라우팅: 직접 멘션된 멤버만, @전체는 팀장만", () => {
  assert.deepEqual(
    routeMembers("@여름이 인스타그램 올려줘").map((m) => m.key),
    ["yeoreumi"],
  );
  assert.deepEqual(
    routeMembers("@전체 공지야").map((m) => m.key),
    ["gaeuli"],
  );
  assert.deepEqual(routeMembers("안녕").map((m) => m.key), []);
  assert.deepEqual(
    routeMembers("@가을이 @열하루 봐줘").map((m) => m.key),
    ["gaeuli", "yeolharu"],
  );
});

test("규칙 답장: 담당·검증·사용량 문구가 맞는다", () => {
  const yeoreumi = routeMembers("@여름이 인스타그램 올려줘")[0];
  assert.match(buildReply(yeoreumi, { text: "@여름이 인스타그램 올려줘", senderName: "서준" }), /인스타그램/);
  const gaeuli = routeMembers("@가을이 업로드 전에 검증해줘")[0];
  assert.match(buildReply(gaeuli, { text: "@가을이 업로드 전에 검증해줘", senderName: "서준" }), /검증/);
  assert.match(
    buildReply(gaeuli, { text: "@가을이 남은 사용량 알려줘", senderName: "서준", remainingPct: 87 }),
    /87%/,
  );
  const haru = routeMembers("@열하루 쓰레드 올려줘")[0];
  assert.match(buildReply(haru, { text: "@열하루 쓰레드 올려줘", senderName: "서준" }), /쓰레드/);
});

test("KST 날짜·초기화 시각: 09:00 KST == 00:00 UTC", () => {
  assert.equal(kstDateString(Date.UTC(2026, 11, 9, 15, 0, 0)), "2026-12-10");
  assert.equal(nextKst9amMs(Date.UTC(2026, 11, 9, 15, 0, 0)), Date.UTC(2026, 11, 10, 0, 0, 0));
  assert.equal(nextKst9amMs(Date.UTC(2026, 11, 10, 0, 0, 0)), Date.UTC(2026, 11, 11, 0, 0, 0));
});

test("잔여 사용량 계산: 100건 예산이면 1건당 1%", () => {
  assert.equal(remainingAfter(0, 100), 100);
  assert.equal(remainingAfter(5, 100), 95);
  assert.equal(remainingAfter(150, 100), 0);
});

test("웹훅 실패 시 규칙 기반으로 폴백한다", async () => {
  const server = http.createServer((_req, res) => {
    res.writeHead(500);
    res.end("nope");
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const port = server.address().port;
  try {
    const gaeuli = routeMembers("@가을이 안녕")[0];
    const out = await generateReply(
      gaeuli,
      { text: "@가을이 안녕", senderName: "서준" },
      { kind: "webhook", webhookUrl: `http://127.0.0.1:${port}/reply`, timeoutMs: 3000 },
    );
    assert.equal(out.source, "rules");
    assert.match(out.text, /가을이/);
  } finally {
    await new Promise((r) => server.close(r));
  }
});

test("웹훅 성공 시 웹훅 답장을 쓴다", async () => {
  const server = http.createServer((_req, res) => {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ text: "웹훅에서 온 답장이야." }));
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const port = server.address().port;
  try {
    const gaeuli = routeMembers("@가을이 안녕")[0];
    const out = await generateReply(
      gaeuli,
      { text: "@가을이 안녕", senderName: "서준" },
      { kind: "webhook", webhookUrl: `http://127.0.0.1:${port}/reply`, timeoutMs: 3000 },
    );
    assert.equal(out.source, "webhook");
    assert.equal(out.text, "웹훅에서 온 답장이야.");
  } finally {
    await new Promise((r) => server.close(r));
  }
});

test("답장 payload: 원문 방(room)을 물려받고, 방이 없으면 넣지 않는다", () => {
  const member = { name: "가을이", agent: "gaeuli" };
  const withRoom = replyPayload(member, "확인했어요", "msg1", "muse");
  assert.equal(withRoom.room, "muse");
  assert.equal(withRoom.inReplyTo, "msg1");
  assert.equal(withRoom.sender, "가을이");
  assert.equal(withRoom.senderType, "agent");
  const legacy = replyPayload(member, "확인했어요", "msg2", "");
  assert.equal("room" in legacy, false);
  assert.equal("inReplyTo" in legacy, true);
});
