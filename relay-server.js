// 객실관리 문자 중계 서버 — 구글 앱스스크립트 → (이 서버의 고정 IP) → api.solapi.com
//
// 솔라피는 문자 발송 API Key에 「허용 IP」를 반드시 등록하게 하고, 클라우드 대역은 인정하지 않습니다.
// 앱스스크립트가 나가는 IP는 구글 대역이라 등록할 수 없으므로, 고정 IP를 가진 이 서버를 거칩니다.
//
// 이 서버는 API Secret을 가지지 않습니다 — 서명(HMAC)은 앱스스크립트가 이미 만들어서
// Authorization 헤더에 담아 보내고, 이 서버는 그 헤더를 그대로 넘기기만 합니다.
//
// 환경변수: RELAY_TOKEN (필수) · PORT (기본 8080) · RELAY_PATHS (쉼표로 구분, 기본 아래 두 개)

'use strict';
const http = require('http');
const https = require('https');
const crypto = require('crypto');

const TOKEN = String(process.env.RELAY_TOKEN || '');
const PORT = Number(process.env.PORT || 8080);
const UP = 'api.solapi.com';
const MAX_BODY = 256 * 1024;      // 문자 한 통이 이보다 클 일은 없습니다
const TIMEOUT = 20000;

// 허용 경로: 보내기 · 잔액 · 잔액 변동내역(사용 내역 — 건당 얼마가 빠졌는지 보려면 필요합니다)
const PATHS = String(process.env.RELAY_PATHS || '/messages/v4/send,/cash/v1/balance,/cash/v1/balance/history')
  .split(',').map(s => s.trim()).filter(Boolean);

if (!TOKEN || TOKEN.length < 16) {
  console.error('RELAY_TOKEN이 없거나 너무 짧습니다 (16자 이상).');
  process.exit(1);
}

const tokenBuf = Buffer.from(TOKEN);
function tokenOk(got) {
  const b = Buffer.from(String(got || ''));
  if (b.length !== tokenBuf.length) return false;      // 길이가 다르면 비교 자체를 건너뜀
  return crypto.timingSafeEqual(b, tokenBuf);
}

function pathOk(url) {
  const p = String(url || '').split('?')[0];
  return PATHS.indexOf(p) >= 0;
}

function log(line) {
  console.log(new Date().toISOString() + ' ' + line);
}

function done(res, code, text, type) {
  if (res.headersSent) return;
  res.writeHead(code, { 'Content-Type': type || 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(text);
}

const server = http.createServer((req, res) => {
  const path = String(req.url || '').split('?')[0];

  // 살아 있는지 확인용 — 열쇠 없이 열려 있지만 아무 정보도 주지 않습니다
  if (req.method === 'GET' && (path === '/healthz' || path === '/')) return done(res, 200, 'ok');

  if (req.method !== 'POST' && req.method !== 'GET') { log('405 ' + req.method + ' ' + path); return done(res, 405, 'method not allowed'); }
  if (!tokenOk(req.headers['x-relay-token'])) { log('403 열쇠 불일치 ' + path); return done(res, 403, 'forbidden'); }
  if (!pathOk(req.url)) { log('403 허용되지 않은 경로 ' + path); return done(res, 403, 'forbidden'); }

  let body = [], size = 0, tooBig = false;
  req.on('data', c => {
    size += c.length;
    if (size > MAX_BODY) { tooBig = true; req.destroy(); return; }
    body.push(c);
  });
  req.on('aborted', () => { if (tooBig) { log('413 ' + path); done(res, 413, 'too large'); } });
  req.on('end', () => {
    if (tooBig) return;
    const payload = Buffer.concat(body);
    const headers = { Host: UP, Accept: 'application/json' };
    if (req.headers.authorization) headers.Authorization = req.headers.authorization;   // 서명은 그대로 넘깁니다
    if (payload.length) {
      headers['Content-Type'] = req.headers['content-type'] || 'application/json';
      headers['Content-Length'] = payload.length;
    }

    const up = https.request({ host: UP, port: 443, method: req.method, path: req.url, headers: headers, timeout: TIMEOUT }, r => {
      const chunks = [];
      r.on('data', c => chunks.push(c));
      r.on('end', () => {
        const out = Buffer.concat(chunks);
        log(r.statusCode + ' ' + req.method + ' ' + path + ' (' + out.length + 'B)');
        if (res.headersSent) return;
        res.writeHead(r.statusCode, { 'Content-Type': r.headers['content-type'] || 'application/json', 'Cache-Control': 'no-store' });
        res.end(out);
      });
    });
    up.on('timeout', () => { log('504 ' + path + ' 응답 없음'); up.destroy(new Error('timeout')); });
    up.on('error', e => { log('502 ' + path + ' ' + e.message); done(res, 502, JSON.stringify({ errorMessage: '중계 서버에서 솔라피에 닿지 못했습니다: ' + e.message }), 'application/json'); });
    if (payload.length) up.write(payload);
    up.end();
  });
});

server.headersTimeout = TIMEOUT + 5000;
server.listen(PORT, '127.0.0.1', () => log('중계 서버 시작 · 127.0.0.1:' + PORT + ' → ' + UP + ' · 허용 경로 ' + PATHS.join(' ')));
