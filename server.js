'use strict';

/*
 * WA Old-iOS bridge
 * -----------------
 * Runs a WhatsApp "linked device" session (Baileys) and exposes a tiny JSON API.
 * Designed to run both on a normal Node 18/20 server and inside nodejs-mobile on iOS 13+.
 *
 * iOS notes:
 * - nodejs-mobile has no WebAssembly. Anything that pulls undici/fetch will crash the process.
 * - We force --no-experimental-fetch via NODE_OPTIONS from the native side.
 * - Pin Baileys to 6.7.x range that still works reasonably on Node 18.
 */


const path = require('path');
const fs = require('fs');
const os = require('os');
const crypto = require('crypto');

// --- nodejs-mobile / old-Node safety ---------------------------------
// Some Baileys deps expect Web Crypto. Node 18 has crypto.webcrypto.
if (!globalThis.crypto) {
  try { globalThis.crypto = crypto.webcrypto; } catch (e) { /* ignore */ }
}
// Guard against accidental process.exit that would kill the whole iOS app.
const _realExit = process.exit;
process.exit = function (code) {
  console.error('[wa] process.exit(' + code + ') blocked on mobile; continuing');
};
process.on('uncaughtException', function (err) {
  console.error('[wa] uncaughtException:', err && (err.stack || err.message || err));
});
process.on('unhandledRejection', function (reason) {
  console.error('[wa] unhandledRejection:', reason);
});

const express = require('express');
const pino = require('pino');
const QRCode = require('qrcode');

// Baileys is published as an ES module, so it is loaded with dynamic import().
// (require() of ESM only works on newer Node releases; import() works everywhere.)
let makeWASocket, useMultiFileAuthState, DisconnectReason,
  fetchLatestBaileysVersion, Browsers, normalizeMessageContent;

async function loadBaileys() {
  // Node 18 (used by nodejs-mobile on iOS) lacks the global Web Crypto object Baileys expects.
  if (!globalThis.crypto) {
    try { globalThis.crypto = crypto.webcrypto; } catch (e) {}
  }

  const mod = await import('@whiskeysockets/baileys');
  // ESM interop: depending on bundler/Node version the useful exports can be on
  // mod, mod.default, or mod.default.default. Walk until we find makeWASocket.
  var root = mod;
  if (root && root.default && typeof root.default !== 'function' && !root.makeWASocket) {
    root = root.default;
  }
  if (root && root.default && typeof root.default === 'function' && !root.makeWASocket) {
    // default export IS makeWASocket
    makeWASocket = root.default;
  } else if (typeof root === 'function') {
    makeWASocket = root;
  } else {
    makeWASocket = root.makeWASocket || (root.default && root.default.makeWASocket);
  }

  useMultiFileAuthState = root.useMultiFileAuthState || mod.useMultiFileAuthState;
  DisconnectReason = root.DisconnectReason || mod.DisconnectReason;
  fetchLatestBaileysVersion = root.fetchLatestBaileysVersion || mod.fetchLatestBaileysVersion;
  Browsers = root.Browsers || mod.Browsers;
  normalizeMessageContent = root.normalizeMessageContent || mod.normalizeMessageContent;

  if (typeof makeWASocket !== 'function') {
    // Last-resort dump so node.log shows the real shape of the module
    console.error('[wa] Baileys import keys:', Object.keys(mod));
    if (mod.default) console.error('[wa] Baileys.default keys:', typeof mod.default, Object.keys(mod.default || {}));
    throw new Error('makeWASocket is not a function after import (got ' + typeof makeWASocket + ')');
  }
  console.log('[wa] Baileys loaded OK, makeWASocket=' + typeof makeWASocket);
}

// ---------------------------------------------------------------- config
const PORT = parseInt(process.env.PORT, 10) || 3000;
const HOST = process.env.HOST || '0.0.0.0';
const AUTH_DIR = process.env.AUTH_DIR || path.join(__dirname, 'auth_state');
const MAX_MSGS_PER_CHAT = 300;

let PASSWORD = process.env.APP_PASSWORD;
let passwordGenerated = false;
if (!PASSWORD) {
  PASSWORD = crypto.randomBytes(6).toString('hex');
  passwordGenerated = true;
}

const logger = pino({ level: process.env.LOG_LEVEL || 'info' });

// ---------------------------------------------------------------- state
const wa = {
  status: 'starting', // starting | qr | connecting | connected | loggedout
  qr: null,           // data: URL (PNG) of the current QR code
  pairingCode: null,
  me: null,
  lastError: null,
  connectingSince: null
};

let sock = null;
let reconnectDelay = 1000;
const chats = {};        // jid -> { jid, ts, last, unread }
const messages = {};     // jid -> [ { id, fromMe, text, ts, who } ]
const contactNames = {}; // jid -> name
const groupNames = {};   // jid -> subject
const groupPending = {};

function toNum(t) {
  if (t && typeof t === 'object' && typeof t.toNumber === 'function') return t.toNumber();
  return Number(t) || 0;
}

function nameFor(jid) {
  return groupNames[jid] || contactNames[jid] || jid.split('@')[0];
}

function describeMessage(m) {
  let c = m.message;
  if (!c) return null;
  try { c = normalizeMessageContent(c) || c; } catch (e) { /* keep raw */ }
  if (c.conversation) return c.conversation;
  if (c.extendedTextMessage && c.extendedTextMessage.text) return c.extendedTextMessage.text;
  if (c.imageMessage) return '[Photo]' + (c.imageMessage.caption ? ' ' + c.imageMessage.caption : '');
  if (c.videoMessage) return '[Video]' + (c.videoMessage.caption ? ' ' + c.videoMessage.caption : '');
  if (c.audioMessage) return c.audioMessage.ptt ? '[Voice message]' : '[Audio]';
  if (c.stickerMessage) return '[Sticker]';
  if (c.documentMessage) return '[Document] ' + (c.documentMessage.fileName || '');
  if (c.contactMessage) return '[Contact] ' + (c.contactMessage.displayName || '');
  if (c.locationMessage) return '[Location]';
  if (c.reactionMessage || c.protocolMessage || c.senderKeyDistributionMessage) return null;
  return '[Unsupported message]';
}

function loadGroupName(jid) {
  if (!sock || groupNames[jid] || groupPending[jid]) return;
  groupPending[jid] = true;
  sock.groupMetadata(jid).then(function (meta) {
    if (meta && meta.subject) groupNames[jid] = meta.subject;
  }).catch(function () { /* ignore */ }).then(function () {
    delete groupPending[jid];
  });
}

function addMessage(m, countUnread) {
  if (!m || !m.key || !m.key.remoteJid) return;
  const jid = m.key.remoteJid;
  if (jid === 'status@broadcast' || jid.indexOf('@newsletter') > -1) return;
  const text = describeMessage(m);
  if (text === null) return;

  const list = messages[jid] || (messages[jid] = []);
  const id = m.key.id;
  for (let i = 0; i < list.length; i++) if (list[i].id === id) return; // dedupe

  const fromMe = !!m.key.fromMe;
  const isGroup = jid.indexOf('@g.us') > -1;
  if (!fromMe && m.pushName) {
    const who = isGroup ? (m.key.participant || '') : jid;
    if (who && !contactNames[who]) contactNames[who] = m.pushName;
  }
  const ts = toNum(m.messageTimestamp) || Math.floor(Date.now() / 1000);
  const who = isGroup && !fromMe
    ? (m.pushName || nameFor(m.key.participant || ''))
    : null;

  list.push({ id: id, fromMe: fromMe, text: text, ts: ts, who: who });
  list.sort(function (a, b) { return a.ts - b.ts; });
  if (list.length > MAX_MSGS_PER_CHAT) list.splice(0, list.length - MAX_MSGS_PER_CHAT);

  const chat = chats[jid] || (chats[jid] = { jid: jid, ts: 0, last: '', unread: 0 });
  if (ts >= chat.ts) {
    chat.ts = ts;
    chat.last = (fromMe ? 'You: ' : '') + text;
  }
  if (countUnread && !fromMe) chat.unread++;
  if (isGroup) loadGroupName(jid);
}

// ------------------------------------------------------------ WhatsApp
async function connect() {
  console.log('[wa] connect() starting, AUTH_DIR=' + AUTH_DIR);
  wa.lastError = null;
  wa.connectingSince = Date.now();
  wa.qr = null;
  wa.pairingCode = null;

  // If we have been stuck connecting with no QR for a long time on a previous
  // attempt, wipe auth so we get a clean QR instead of a zombie session.
  try {
    if (fs.existsSync(AUTH_DIR)) {
      const files = fs.readdirSync(AUTH_DIR);
      console.log('[wa] auth files:', files.join(', ') || '(empty)');
    }
  } catch (e) {}

  const { state: auth, saveCreds } = await useMultiFileAuthState(AUTH_DIR);

  // Prefer a live WA Web version. Fall back to a recent known-good tuple if
  // the phone cannot reach the version endpoint (common on restricted networks).
  let version = [2, 3000, 1025190524];
  try {
    const vPromise = fetchLatestBaileysVersion();
    const timeout = new Promise(function (_, reject) {
      setTimeout(function () { reject(new Error('version fetch timeout')); }, 6000);
    });
    const result = await Promise.race([vPromise, timeout]);
    if (result && result.version) {
      version = result.version;
      console.log('[wa] using fetched version', version.join('.'));
    }
  } catch (e) {
    console.log('[wa] version fetch failed, using fallback', version.join('.'), '-', e && e.message);
  }

  wa.status = 'connecting';

  // Close any previous socket cleanly
  if (sock) {
    try { sock.ev.removeAllListeners(); sock.end(undefined); } catch (e) {}
    sock = null;
  }

  const s = makeWASocket({
    version: version,
    auth: auth,
    logger: logger,
    browser: Browsers.ubuntu('Chrome'),
    printQRInTerminal: false,
    syncFullHistory: false,
    markOnlineOnConnect: false,
    connectTimeoutMs: 45000,
    defaultQueryTimeoutMs: 45000,
    keepAliveIntervalMs: 20000,
    retryRequestDelayMs: 500,
    emitOwnEvents: false,
    fireInitQueries: true,
    generateHighQualityLinkPreview: false
  });
  sock = s;

  s.ev.on('creds.update', saveCreds);

  s.ev.on('connection.update', async function (u) {
    console.log('[wa] connection.update', JSON.stringify({
      connection: u.connection,
      hasQr: !!u.qr,
      isNewLogin: u.isNewLogin
    }));

    if (u.qr) {
      wa.status = 'qr';
      wa.lastError = null;
      try {
        wa.qr = await QRCode.toDataURL(u.qr, { margin: 2, width: 320 });
        console.log('[wa] QR ready');
      } catch (e) {
        console.error('[wa] QR render failed', e && e.message);
        wa.lastError = 'QR render failed: ' + (e && e.message);
      }
    }

    if (u.connection === 'open') {
      wa.status = 'connected';
      wa.qr = null;
      wa.pairingCode = null;
      wa.me = s.user ? s.user.id : null;
      wa.lastError = null;
      wa.connectingSince = null;
      reconnectDelay = 1000;
      console.log('[wa] connected as', wa.me);
    }

    if (u.connection === 'close') {
      const err = u.lastDisconnect && u.lastDisconnect.error;
      const code = err && err.output && err.output.statusCode;
      const msg = err && (err.message || (err.output && err.output.payload && err.output.payload.message));
      wa.qr = null;
      wa.pairingCode = null;
      wa.lastError = (code != null ? ('code ' + code + ': ') : '') + (msg || 'connection closed');
      console.log('[wa] connection closed', wa.lastError);

      // restartRequired (515) = expected after QR scan; just reconnect
      const restartRequired = code === 515 || code === DisconnectReason.restartRequired;
      const loggedOut = code === DisconnectReason.loggedOut || code === 401;

      if (loggedOut) {
        console.log('[wa] logged out; clearing session');
        wa.status = 'loggedout';
        wa.me = null;
        clearAuthAndMemory();
        setTimeout(function () { connect().catch(onConnectError); }, 1500);
      } else {
        wa.status = 'connecting';
        const delay = restartRequired ? 1000 : reconnectDelay;
        console.log('[wa] retrying in ' + delay + 'ms');
        setTimeout(function () { connect().catch(onConnectError); }, delay);
        if (!restartRequired) {
          reconnectDelay = Math.min(reconnectDelay * 2, 30000);
        }
      }
    }
  });

  s.ev.on('messaging-history.set', function (h) {
    (h.contacts || []).forEach(function (c) {
      if (c.id && (c.name || c.notify)) contactNames[c.id] = c.name || c.notify;
    });
    (h.chats || []).forEach(function (c) {
      if (!c.id || c.id === 'status@broadcast') return;
      if (c.name && c.id.indexOf('@g.us') > -1) groupNames[c.id] = c.name;
      else if (c.name && !contactNames[c.id]) contactNames[c.id] = c.name;
    });
    (h.messages || []).forEach(function (m) { addMessage(m, false); });
  });

  s.ev.on('contacts.upsert', function (list) {
    list.forEach(function (c) {
      if (c.id && (c.name || c.notify)) contactNames[c.id] = c.name || c.notify;
    });
  });

  s.ev.on('chats.upsert', function (list) {
    list.forEach(function (c) {
      if (!c.id || c.id === 'status@broadcast') return;
      if (c.name && c.id.indexOf('@g.us') > -1) groupNames[c.id] = c.name;
    });
  });

  s.ev.on('messages.upsert', function (ev) {
    ev.messages.forEach(function (m) { addMessage(m, ev.type === 'notify'); });
  });

  // Watchdog: if still connecting with no QR after 40s, wipe auth and retry once
  setTimeout(function () {
    if (wa.status === 'connecting' && !wa.qr && sock === s) {
      console.log('[wa] watchdog: still connecting with no QR after 40s — clearing auth');
      wa.lastError = 'No QR after 40s. Cleared session and retrying.';
      try { s.ev.removeAllListeners(); s.end(undefined); } catch (e) {}
      sock = null;
      clearAuthAndMemory();
      reconnectDelay = 1500;
      setTimeout(function () { connect().catch(onConnectError); }, 1500);
    }
  }, 40000);
}

function clearAuthAndMemory() {
  try { fs.rmSync(AUTH_DIR, { recursive: true, force: true }); } catch (e) {}
  try { fs.mkdirSync(AUTH_DIR, { recursive: true }); } catch (e) {}
  Object.keys(chats).forEach(function (k) { delete chats[k]; });
  Object.keys(messages).forEach(function (k) { delete messages[k]; });
  Object.keys(contactNames).forEach(function (k) { delete contactNames[k]; });
  Object.keys(groupNames).forEach(function (k) { delete groupNames[k]; });
}

function onConnectError(e) {
  console.error('[wa] connect error:', e && (e.stack || e.message || e));
  wa.lastError = 'connect error: ' + (e && e.message ? e.message : String(e));
  wa.status = 'connecting';
  setTimeout(function () { connect().catch(onConnectError); }, reconnectDelay);
  reconnectDelay = Math.min(reconnectDelay * 2, 30000);
}

// ----------------------------------------------------------------- API
const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '100kb' }));

// Old Safari versions cache aggressively (even POSTs on iOS 6), so never cache the API.
app.use('/api', function (req, res, next) {
  res.set({
    'Cache-Control': 'no-cache, no-store, must-revalidate',
    'Pragma': 'no-cache',
    'Expires': '0'
  });
  next();
});

const fails = {}; // ip -> { count, first }
const WINDOW_MS = 10 * 60 * 1000;

function safeEqual(a, b) {
  const ha = crypto.createHash('sha256').update(String(a)).digest();
  const hb = crypto.createHash('sha256').update(String(b)).digest();
  return crypto.timingSafeEqual(ha, hb);
}

function auth(req, res, next) {
  const ip = req.ip;
  const f = fails[ip];
  if (f && Date.now() - f.first >= WINDOW_MS) delete fails[ip];
  if (fails[ip] && fails[ip].count >= 10) {
    return res.status(429).json({ error: 'Too many failed attempts. Try again later.' });
  }
  let given = req.get('x-auth') || '';
  try { given = decodeURIComponent(given); } catch (e) { /* use raw */ }
  if (safeEqual(given, PASSWORD)) return next();
  if (!fails[ip]) fails[ip] = { count: 0, first: Date.now() };
  fails[ip].count++;
  res.status(401).json({ error: 'unauthorized' });
}

const JID_RE = /^(\d{5,20}(:\d+)?@(s\.whatsapp\.net|lid)|[\d-]+@g\.us)$/;

app.get('/api/status', auth, function (req, res) {
  res.json({
    status: wa.status,
    qr: wa.qr,
    pairingCode: wa.pairingCode,
    me: wa.me,
    lastError: wa.lastError || null,
    connectingForMs: wa.connectingSince ? (Date.now() - wa.connectingSince) : null,
    hasSock: !!sock
  });
});

app.post('/api/pair', auth, async function (req, res) {
  const phone = String((req.body && req.body.phone) || '').replace(/\D/g, '');
  if (phone.length < 7 || phone.length > 15) {
    return res.status(400).json({ error: 'Enter the full number with country code, digits only.' });
  }
  if (!sock) {
    return res.status(409).json({ error: 'Server is still starting. Wait a few seconds and try again.' });
  }
  if (wa.status === 'connected') {
    return res.status(409).json({ error: 'Already linked. Log out first if you want to re-pair.' });
  }
  // Baileys accepts requestPairingCode while the socket is connecting or showing QR.
  try {
    console.log('[wa] requestPairingCode for', phone);
    const code = await sock.requestPairingCode(phone);
    wa.pairingCode = code;
    console.log('[wa] pairing code issued');
    res.json({ code: code });
  } catch (e) {
    console.error('[wa] pairing failed:', e && e.message);
    res.status(500).json({ error: 'Could not get a pairing code: ' + (e && e.message) });
  }
});

app.get('/api/chats', auth, function (req, res) {
  const out = Object.keys(chats).map(function (jid) {
    const c = chats[jid];
    return {
      jid: jid,
      name: nameFor(jid),
      last: c.last,
      ts: c.ts,
      unread: c.unread,
      group: jid.indexOf('@g.us') > -1
    };
  });
  out.sort(function (a, b) { return b.ts - a.ts; });
  res.json(out.slice(0, 100));
});

app.get('/api/messages', auth, function (req, res) {
  const jid = String(req.query.jid || '');
  if (!JID_RE.test(jid)) return res.status(400).json({ error: 'bad jid' });
  if (chats[jid]) chats[jid].unread = 0;
  res.json({ jid: jid, name: nameFor(jid), messages: messages[jid] || [] });
});

app.post('/api/send', auth, async function (req, res) {
  const jid = String((req.body && req.body.jid) || '');
  const text = String((req.body && req.body.text) || '').slice(0, 4000);
  if (!JID_RE.test(jid)) return res.status(400).json({ error: 'bad jid' });
  if (!text.trim()) return res.status(400).json({ error: 'empty message' });
  if (!sock || wa.status !== 'connected') return res.status(409).json({ error: 'Not connected to WhatsApp.' });
  try {
    const sent = await sock.sendMessage(jid, { text: text });
    if (sent) addMessage(sent, false);
    res.json({ ok: true });
  } catch (e) {
    res.status(500).json({ error: 'Send failed: ' + (e && e.message) });
  }
});

app.post('/api/logout', auth, async function (req, res) {
  try {
    if (sock && wa.status === 'connected') await sock.logout();
  } catch (e) { /* the close handler resets state */ }
  res.json({ ok: true });
});

// Force-clear session and reconnect (use when stuck on "Connecting…")
app.post('/api/reset', auth, async function (req, res) {
  console.log('[wa] /api/reset requested');
  try {
    if (sock) {
      try { sock.ev.removeAllListeners(); sock.end(undefined); } catch (e) {}
      sock = null;
    }
  } catch (e) {}
  clearAuthAndMemory();
  wa.status = 'connecting';
  wa.qr = null;
  wa.pairingCode = null;
  wa.me = null;
  wa.lastError = 'Session reset by user';
  wa.connectingSince = Date.now();
  reconnectDelay = 1000;
  setTimeout(function () { connect().catch(onConnectError); }, 500);
  res.json({ ok: true });
});

app.use(express.static(path.join(__dirname, 'public'), { maxAge: 0 }));

// -------------------------------------------------------------- startup
app.listen(PORT, HOST, function () {
  console.log('WA Old-iOS bridge listening on port ' + PORT);
  const nets = os.networkInterfaces();
  Object.keys(nets).forEach(function (n) {
    nets[n].forEach(function (a) {
      if (a.family === 'IPv4' && !a.internal) console.log('  open  http://' + a.address + ':' + PORT + '/  on your iOS device');
    });
  });
  if (passwordGenerated) {
    console.log('  No APP_PASSWORD set. Temporary password for this run: ' + PASSWORD);
  }
  loadBaileys().then(connect).catch(onConnectError);
});
