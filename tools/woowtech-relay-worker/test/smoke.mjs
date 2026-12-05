import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import WebSocket from "ws";
import { readFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";

const live = process.env.RELAY_LIVE === "1";
const origin = live ? "https://assistant-relay.woowtech.io" : "http://127.0.0.1:18793";
const dataDir = live ? null : mkdtempSync(tmpdir()+'/relay-smoke-');
const owner = live ? readFileSync(process.env.RELAY_OWNER_FILE, "utf8").trim() : "local-test-owner-key-at-least-thirty-two-characters";
const reportAdmin = "local-test-report-admin-key-at-least-thirty-two-characters";
const child = live ? null : spawn("node", ["node_modules/wrangler/bin/wrangler.js", "dev", "--local", "--ip", "127.0.0.1", "--port", "18793", "--persist-to", dataDir, "--var", `OWNER_KEY:${owner}`, "--var", `REPORT_ADMIN_KEY:${reportAdmin}`], { stdio: ["ignore", "pipe", "pipe"] });
let output = "";
child?.stdout.on("data", (b) => output += b);
child?.stderr.on("data", (b) => output += b);

async function waitReady() {
  for (let i = 0; i < 100; i++) {
    try { if ((await fetch(origin + "/healthz", { headers: { host: "assistant-relay.woowtech.io" } })).ok) return; } catch {}
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error("wrangler dev did not become ready\n" + output);
}

async function form(action, key = owner, extra = {}) {
  return fetch(origin + "/admin", {
    method: "POST",
    headers: { host: "assistant-relay.woowtech.io", "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ owner_key: key, action, ...extra })
  });
}

try {
  await waitReady();
  let response = await fetch(origin + "/", { headers: { host: "assistant-relay.woowtech.io" } });
  assert.equal(response.status, 200);
  let page = await response.text();
  assert.match(page, /渥屋助理遠端中繼/);
  assert.match(page, /<main><section class="play-note">.*io\.woowtech\.assistant.*href="\/privacy\/play"/s, 'homepage says what the Play app uses');
  assert.doesNotMatch(page, /OWNER_KEY|local-test-owner/);
  assert.match(response.headers.get("content-security-policy"), /default-src 'none'/);
  response = await fetch(origin + '/privacy/play', { headers: { host: 'assistant-relay.woowtech.io' } });
  assert.equal(response.status, 200, 'privacy policy works without sign-in');
  assert.match(response.headers.get('content-type'), /text\/html/);
  const privacy = await response.text();
  assert.match(privacy, /io\.woowtech\.assistant/);
  assert.match(privacy, /woowtech@designsmart\.com\.tw/);
  assert.match(privacy, /30 days/);
  for (const text of ['xAI', 'OpenRouter', 'Connect a computer (remote gateway)', '連接電腦（遠端閘道）', 'Generating, saving and sharing documents', '產生、儲存及分享文件', 'November 21, 2026']) assert.ok(privacy.includes(text), text);
  assert.ok(page.includes('remote access must then be enabled in the app'));
  assert.doesNotMatch(page, /does not use this site's sign-in/);
  assert.doesNotMatch(privacy, /OWNER_KEY|REPORT_ADMIN_KEY/);
  for (const text of ['渥屋助理（woowtech agent）隱私權政策', 'woowtech agent (渥屋助理) Privacy Policy', 'WOOW TECH CO., LTD.',
    '自動記住我說過的事', 'Remember what I say', '使用 ChatGPT 繼續', 'Continue with ChatGPT', '<h2>刪除資料</h2>', '<h2>Deleting your data</h2>'])
    assert.ok(privacy.includes(text), 'privacy policy covers: ' + text);
  assert.doesNotMatch(privacy, /Play edition|商店版|Google Play 版|WoowTech Assistant/, 'one app name, no edition wording');
  response = await fetch(origin + '/privacy/play', { method: 'HEAD', headers: { host: 'assistant-relay.woowtech.io' } });
  assert.equal(response.status, 200, 'privacy policy answers HEAD for link checkers');
  assert.match(response.headers.get('content-type'), /text\/html/);
  assert.equal(await response.text(), '');

  response = await fetch(origin + '/privacy/ios', { headers: { host: 'assistant-relay.woowtech.io' } });
  assert.equal(response.status, 200, 'iOS privacy policy works without sign-in');
  assert.match(response.headers.get('content-type'), /text\/html/);
  assert.match(response.headers.get('content-security-policy'), /style-src 'self'/);
  const iosPrivacy = await response.text();
  for (const text of ['渥屋助理（woowtech agent）iOS 隱私權政策', 'woowtech agent (渥屋助理) iOS Privacy Policy', 'WOOW TECH CO., LTD.',
    'woowtech@designsmart.com.tw', '從做過的事裡學（技能和操作路線）', 'Learn from past tasks (skills and routes)',
    '<h2>刪除資料</h2>', '<h2>Deleting your data</h2>', '<link rel="stylesheet" href="/privacy/ios.css">',
    // The App Store build signs in with ChatGPT (Settings › Model › Sign in with an account) since build 277.
    '用 ChatGPT 帳號登入（選用）', '「設定 › 模型 › 用帳號登入」', 'Signing in with ChatGPT (optional)',
    'Settings › Model › Sign in with an account',
    // 0.2.0 (build 292): MCP OAuth sign-in, sign-ins coming back on 127.0.0.1, browser downloads and file_create.
    'MCP 伺服器的 OAuth 登入（選用）', 'Signing in to an MCP server with OAuth (optional)',
    '「進階：自行註冊的用戶端」', '“Advanced: your own registered client”',
    'App 不會刪除先前的登記', 'the app does not delete earlier registrations',
    '發出登入憑證的位址', 'the address that issues the sign-in credentials',
    '不會請伺服器撤銷授權', 'it does not ask the server to revoke access',
    '您輸入的 HTTP 位址', 'HTTP addresses you enter',
    '為這次登入開啟的 http://127.0.0.1 位址', 'an http://127.0.0.1 address the app opens on this device',
    '要下載這個檔案嗎？', 'Download this file?',
    '「需要你處理：下載檔案」', '“Needs you: Download a file”',
    '助理建立的檔案：', 'Files the assistant makes:',
    '分享完成後約 30 秒刪除', 'after a completed share, about 30 seconds later',
    'woowtechbot 網站設定檔與服務資料', 'woowtechbot website profiles and service data',
    '網站可能透過 iOS 與 WebKit 請求定位授權', 'A website may request location access through iOS and WebKit',
    '不代表刪除遠端帳戶', 'does not mean deletion of a remote account',
    '服務端資料庫', 'stored in the service database',
    '不保證移除座標', 'does not guarantee removal of coordinates',
    'Firebase 訊息自動初始化與分析資料收集設定為停用', 'Firebase messaging auto-initialization and analytics collection are disabled',
    '一般內建瀏覽器的下載', 'General built-in browser downloads',
    '單一檔案最多 2 GiB、暫存合計最多 4 GiB、一次 1 個', 'Each file is limited to 2 GiB',
    '不包括各自獨立的 woowtechbot 網站設定檔', 'does not include the independent woowtechbot website profiles',
    '不保證第一次啟動已清除', 'clearance on the first launch is not guaranteed',
    '該標記本身不保證模型供應商已收到內容', 'the marker alone does not guarantee that the model provider received it',
    '處理結果為空的 HA context 更新', 'An HA context update whose processed result is empty'])
    assert.ok(iosPrivacy.includes(text), 'iOS privacy policy covers: ' + text);
  assert.doesNotMatch(iosPrivacy, /<style|<script|<!--|OWNER_KEY|REPORT_ADMIN_KEY|xAI 帳號|xAI account|Baidu|百度/,
    'no inline style or script, no draft notes, no feature the App Store build lacks');
  assert.doesNotMatch(iosPrivacy, /內建瀏覽器不下載檔案|does not download files|任務分頁不下載檔案|App 不接受 HTTP 位址|does not accept HTTP addresses,/,
    'no sentence from before 0.2.0 that says the app never downloads or never takes an HTTP address');
  assert.doesNotMatch(iosPrivacy, /App 不要求定位|does not ask for location|iOS 版沒有內建分析|iOS app includes no analytics/, 'no obsolete location or SDK absence claim');
  const iosArticles = ['zh', 'en'].map((id) => iosPrivacy.match(new RegExp(`<article id="${id}"[\\s\\S]*?</article>`))?.[0] ?? '');
  for (const tag of ['<h2>', '<p>', '<li>'])
    assert.equal(iosArticles[0].split(tag).length, iosArticles[1].split(tag).length, 'iOS policy articles mirror each other: ' + tag);
  response = await fetch(origin + '/privacy/ios', { method: 'HEAD', headers: { host: 'assistant-relay.woowtech.io' } });
  assert.equal(response.status, 200, 'iOS privacy policy answers HEAD for link checkers');
  assert.equal(await response.text(), '');
  response = await fetch(origin + '/privacy/ios.css', { headers: { host: 'assistant-relay.woowtech.io' } });
  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-type'), /text\/css/);
  assert.match(await response.text(), /^body\{.*ul\{margin:\.6em 0;padding-left:1\.4em\}li\{margin:\.25em 0\}$/s);

  const reportId = '123e4567-e89b-42d3-a456-426614174000';
  const reportBody = { id: reportId, reason: 'incorrect', note: 'test note', response: 'test response', created_at_ms: Date.now() };
  const reportHeaders = { host: 'assistant-relay.woowtech.io', 'cf-connecting-ip': '192.0.2.42', 'content-type': 'application/json' };
  response = await fetch(origin + '/api/v1/ai-reports', { method: 'POST', headers: reportHeaders, body: JSON.stringify(reportBody) });
  assert.equal(response.status, 201, 'unpaired report intake');
  const acceptedReport = await response.json();
  assert.deepEqual({ id: acceptedReport.id, accepted: acceptedReport.accepted }, { id: reportId, accepted: true });
  assert.match(acceptedReport.deletion_receipt, /^[A-Za-z0-9_-]{43}$/);
  response = await fetch(origin + '/api/v1/ai-reports', { method: 'POST', headers: reportHeaders, body: JSON.stringify(reportBody) });
  assert.equal(response.status, 201);
  assert.deepEqual(await response.json(), { id: reportId, accepted: true });
  response = await fetch(origin + '/admin/ai-reports', { headers: { host: 'assistant-relay.woowtech.io', authorization: 'Bearer wrong' } });
  assert.equal(response.status, 403);
  response = await fetch(origin + '/admin/ai-reports', { headers: { host: 'assistant-relay.woowtech.io', 'x-report-owner': 'yes' } });
  assert.equal(response.status, 403, 'forged internal owner header');
  response = await fetch(origin + '/admin/ai-reports', { headers: { host: 'assistant-relay.woowtech.io', authorization: 'Bearer ' + owner } });
  assert.equal(response.status, 200);
  assert.equal((await response.json()).reports[0].response, reportBody.response);
  if (!live) {
    response = await fetch(origin + '/admin/ai-reports', { headers: { host: 'assistant-relay.woowtech.io', authorization: 'Bearer ' + reportAdmin } });
    assert.equal(response.status, 200, 'dedicated report reviewer key');
    assert.equal((await response.json()).reports[0].id, reportId);
  }
  response = await fetch(origin + '/api/v1/ai-reports/' + reportId, { method: 'DELETE', headers: { host: 'assistant-relay.woowtech.io', authorization: 'Bearer ' + acceptedReport.deletion_receipt } });
  assert.equal(response.status, 200);
  response = await fetch(origin + '/admin/ai-reports', { headers: { host: 'assistant-relay.woowtech.io', authorization: 'Bearer ' + owner } });
  assert.equal((await response.json()).reports.length, 0);
  if (!live) {
    // Reviewers can share one exit IP: 60 reports per source IP per hour are accepted, the 61st is not.
    const burst = { ...reportHeaders, 'cf-connecting-ip': '192.0.2.43' };
    for (let i = 0; i <= 60; i++) {
      const id = '223e4567-e89b-42d3-a456-' + String(426614174000 + i);
      response = await fetch(origin + '/api/v1/ai-reports', { method: 'POST', headers: burst, body: JSON.stringify({ ...reportBody, id }) });
      await response.arrayBuffer();
      assert.equal(response.status, i < 60 ? 201 : 429, `report ${i + 1} from one source IP`);
    }
  }

  response = await form("status", "wrong");
  assert.equal(response.status, 403);
  assert.doesNotMatch(await response.text(), /local-test-owner/);

  response = await form("pair");
  assert.equal(response.status, 200);
  page = await response.text();
  const code = page.match(/<output>([A-Za-z0-9_-]{16})<\/output>/)?.[1];
  assert.equal(code?.length, 16);

  const simultaneous = await Promise.all([0, 1].map(() => fetch(origin + "/pair", { method: "POST", headers: { host: "assistant-relay.woowtech.io", "content-type": "application/json" }, body: JSON.stringify({ code }) })));
  assert.equal(simultaneous.filter(r => r.status === 200).length, 1, "only one concurrent pairing may succeed");
  response = simultaneous.find(r => r.status === 200);
  const paired = await response.json();
  assert.equal(paired.mcpUrl, "https://assistant-relay.woowtech.io/mcp");
  assert.ok(paired.deviceToken.length >= 40);
  assert.deepEqual(Object.keys(paired).sort(),['deviceToken','mcpUrl']);
  const info=await fetch(origin+'/device/info',{headers:{host:'assistant-relay.woowtech.io',authorization:'Bearer '+paired.deviceToken}});
  assert.equal(info.status,200);
  assert.equal((await info.json()).mcpUrl,'https://assistant-relay.woowtech.io/mcp');

  response = await fetch(origin + "/pair", { method: "POST", headers: { host: "assistant-relay.woowtech.io", "content-type": "application/json" }, body: JSON.stringify({ code }) });
  assert.equal(response.status, 403);

  response = await form("status");
  assert.match(await response.text(), /目前離線/);

  const ws = new WebSocket(origin.replace("http", "ws") + "/device", ["mika-relay.v2"], { headers: { host: "assistant-relay.woowtech.io", authorization: `Bearer ${paired.deviceToken}` } });
  await new Promise((resolve, reject) => { ws.addEventListener("open", resolve, { once: true }); ws.addEventListener("error", reject, { once: true }); });
  response = await form("status");
  assert.match(await response.text(), /手機通道已連線/);

  const requestFrame = new Promise((resolve) => ws.addEventListener("message", (event) => resolve(JSON.parse(event.data)), { once: true }));
  const proxied = fetch(origin + "/api/v1/tasks?limit=1", { headers: { host: "assistant-relay.woowtech.io", authorization: "Bearer phone-access", "x-mika-client": "smoke" } });
  const frame = await requestFrame;
  assert.equal(frame.type, "request");
  assert.equal(frame.path, "/api/v1/tasks");
  assert.equal(frame.query, "limit=1");
  assert.equal(frame.headers.authorization, "Bearer phone-access");
  ws.send(JSON.stringify({ type: "response", id: frame.id, status: 200, headers: { "content-type": "application/json" }, body: btoa('{"ok":true}') }));
  response = await proxied;
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true });

  for (const status of [502, 504, 204]) {
    const next = new Promise(resolve => ws.addEventListener("message", e => resolve(JSON.parse(e.data)), { once: true }));
    const call = fetch(origin + "/mcp", { method: "POST", headers: { host: "assistant-relay.woowtech.io" }, body: "{}" });
    const f = await next;
    ws.send(JSON.stringify({ type: "response", id: f.id, status, body: status === 204 ? "" : btoa("phone response") }));
    const result = await call;
    assert.equal(result.status, status);
    assert.equal(await result.text(), status === 204 ? "" : "phone response");
  }

  response = await fetch(origin + "/admin", { method: "POST", headers: { host: "assistant-relay.woowtech.io", origin: "https://untrusted.example", "content-type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ owner_key: owner, action: "revoke", confirm: "yes" }) });
  assert.equal(response.status, 403);
  response = await fetch(origin + "/mcp", { method: "POST", headers: { host: "assistant-relay.woowtech.io" }, body: "x".repeat(1048577) });
  assert.equal(response.status, 413);

  response = await fetch(origin + "/device", { method: "DELETE", headers: { host: "assistant-relay.woowtech.io", authorization: `Bearer ${paired.deviceToken}` } });
  assert.equal(response.status, 204);
  response = await fetch(origin + "/device", { headers: { host: "assistant-relay.woowtech.io", authorization: `Bearer ${paired.deviceToken}` } });
  assert.equal(response.status, 401);
  console.log("PASS: page security, Play privacy policy (GET/HEAD), iOS privacy policy (GET/HEAD/CSS), report intake/deletion/per-IP limit, owner auth, concurrent single-use pairing, offline/online state, mika-relay.v2 forwarding, transparent 502/504/204, cross-origin rejection, body limit, device revoke");
} finally {
  child?.kill("SIGTERM");
  if (child) await Promise.race([new Promise((resolve) => child.once("exit", resolve)), new Promise((resolve) => setTimeout(resolve, 3000))]);
  if(dataDir)rmSync(dataDir,{recursive:true,force:true});
}
