// Tapis Noir : notifications quand l'application est fermée (Cloudflare Worker, offre gratuite).
//
// POST /notify, en-tête « Authorization: Bearer <jeton Firebase du joueur> »
//   { k: 'turn' | 'invite' | 'public' | 'friend', to?: uid, c: code du salon, g?: jeu }
//
// Chaque demande est vérifiée dans la base avant tout envoi :
//   turn   : l'appelant est l'hôte du salon, le destinataire en fait partie ;
//   invite : l'invitation existe déjà dans la base (les règles la réservent aux amis) ;
//   friend : la demande d'ami existe déjà dans la base ;
//   public : l'appelant héberge ce salon public ; ses amis sont prévenus.
// Le seul secret, la clé du compte de service (SA), se dépose avec « wrangler secret put SA ».

const PROJECT = 'budget-master-pro-27c23';
const DB = 'https://budget-master-pro-27c23-default-rtdb.europe-west1.firebasedatabase.app/cardchaos';
const SITE = 'https://zelyvaro.github.io/Tapis-Noir/';
const KINDS = { turn: 't', invite: 'i', public: 'p', friend: 'r' };
const GAMES = {
  quinze: ['+15', '+15'], president: ['Président', 'President'], huit: ['8 américain', 'Crazy Eights'],
  menteur: ['Menteur', 'Liar'], bataille: ['Bataille', 'War'], chevaux: ['Petits chevaux', 'Ludo Horses'],
  belote: ['Belote', 'Belote'], dame: ['Dame de pique', 'Hearts'], rami: ['Rami', 'Rummy'],
  puissance4: ['4 en ligne', 'Four in a Row'], dames: ['Dames', 'Draughts'], reversi: ['Reversi', 'Reversi'],
  morpion: ['Morpion', 'Gomoku'], navale: ['Bataille navale', 'Battleships'], yams: ['Yams', 'Yams'],
};
// Délai minimal entre deux envois identiques, en secondes.
const PAUSE = { turn: 25, invite: 20, public: 600, friend: 3600 };

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type',
  'Access-Control-Max-Age': '86400',
};
const reply = (status, body = {}) => new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

export default {
  async fetch(req, env) {
    if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    if (req.method !== 'POST' || new URL(req.url).pathname !== '/notify') return reply(404);
    try {
      const uid = await verify((req.headers.get('Authorization') || '').replace(/^Bearer /, ''));
      if (!uid) return reply(401, { e: 'auth' });
      const b = await req.json().catch(() => null);
      if (!b || !KINDS[b.k] || !/^[A-Z0-9]{6}$/.test(String(b.c || '')) && b.k !== 'friend') return reply(400, { e: 'bad' });
      if (b.to !== undefined && !/^[A-Za-z0-9]{10,64}$/.test(String(b.to))) return reply(400, { e: 'bad' });
      const game = GAMES[b.g] ? b.g : null;
      const sent = await handle(env, uid, b, game);
      return reply(200, { n: sent });
    } catch (e) {
      return reply(500, { e: String(e && e.message || e).slice(0, 120) });
    }
  },
};

async function handle(env, uid, b, game) {
  const db = new Db(await access(env));
  const now = Date.now();
  switch (b.k) {
    case 'turn': {
      const live = await db.get(`rooms/${b.c}/live`);
      if (!live || live.host !== uid || !b.to) return 0;
      if (!(await db.get(`rooms/${b.c}/beat/${b.to}`))) return 0;
      if (!(await db.pause(`turn/${b.c}/${b.to}`, PAUSE.turn, now))) return 0;
      return send(db, b.to, 'turn', l => [l ? 'Your turn' : 'À toi de jouer', name(game, l) || 'Tapis Noir'], b.c, 120);
    }
    case 'invite': {
      const inv = b.to && await db.get(`invites/${b.to}/${uid}`);
      if (!inv || inv.c !== b.c || now - (inv.at || 0) > 120000) return 0;
      if (!(await db.pause(`invite/${b.to}/${uid}`, PAUSE.invite, now))) return 0;
      const n = clean(inv.n);
      return send(db, b.to, 'invite', l => [l ? `${n} invites you` : `${n} t'invite`, [name(game, l), b.c].filter(Boolean).join(' · ')], b.c, 600);
    }
    case 'friend': {
      const r = b.to && await db.get(`requests/${b.to}/${uid}`);
      if (!r) return 0;
      if (!(await db.pause(`friend/${b.to}/${uid}`, PAUSE.friend, now))) return 0;
      const n = clean(r.n);
      return send(db, b.to, 'friend', l => [l ? 'Friend request' : "Demande d'ami", n], null, 86400);
    }
    case 'public': {
      const live = await db.get(`rooms/${b.c}/live`), lob = await db.get(`lobbies/${b.c}`);
      if (!live || live.host !== uid || !lob) return 0;
      if (!(await db.pause(`public/${uid}`, PAUSE.public, now))) return 0;
      const friends = Object.keys((await db.get(`friends/${uid}`, true)) || {}).slice(0, 200);
      const n = clean(lob.hn);
      let total = 0;
      for (const to of friends) {
        total += await send(db, to, 'public', l => [l ? `${n} is waiting for players` : `${n} attend des joueurs`, `${l ? 'Public game' : 'Partie publique'}${game ? ' · ' + name(game, l) : ''}`], b.c, 600);
      }
      return total;
    }
  }
  return 0;
}

const name = (g, en) => (g ? GAMES[g][en ? 1 : 0] : '');
const clean = s => String(s || '?').replace(/[\u0000-\u001f<>]/g, '').slice(0, 16);

/** Envoie à chaque appareil du joueur qui accepte ce type de notification. */
async function send(db, to, kind, text, code, ttl) {
  const devices = (await db.get(`push/${to}`)) || {};
  const flag = KINDS[kind];
  let n = 0, inbox = false;
  for (const [key, d] of Object.entries(devices)) {
    if (!d || typeof d !== 'object' || (d.f && !String(d.f).includes(flag))) continue;
    const [title, body] = text(d.l === 'en');
    if (d.p === 'desktop') {
      // L'application Windows écoute sa boîte, même fenêtre fermée.
      if (inbox || Date.now() - (d.at || 0) > 30 * 86400000) continue;
      inbox = true;
      await db.post(`inbox/${to}`, { k: kind, ti: title, b: body, c: code || '', at: { '.sv': 'timestamp' } });
      n++;
      continue;
    }
    if (typeof d.t !== 'string') continue;
    const message = { token: d.t };
    if (d.p === 'android') {
      // Message de données : l'application l'affiche elle-même, dans la langue du joueur.
      message.data = { k: kind, ti: title, b: body, c: code || '' };
      message.android = { priority: 'HIGH', ttl: `${ttl}s` };
    } else {
      message.webpush = {
        headers: { TTL: String(ttl), Urgency: 'high' },
        notification: { title, body, icon: SITE + 'icone-192.png', badge: SITE + 'icone-192.png', tag: `${kind}${code || ''}`, renotify: true },
        fcm_options: { link: code ? `${SITE}?code=${code}` : SITE },
      };
    }
    const r = await fetch(`https://fcm.googleapis.com/v1/projects/${PROJECT}/messages:send`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${db.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ message }),
    });
    if (r.ok) n++;
    else if (r.status === 404 || r.status === 400) await db.put(`push/${to}/${key}`, null); // appareil désinstallé
  }
  return n;
}

/* ---------- Base de données, avec les droits du compte de service ---------- */

class Db {
  constructor(token) { this.token = token; }
  url(path, shallow) { return `${DB}/${path}.json?access_token=${this.token}${shallow ? '&shallow=true' : ''}`; }
  async get(path, shallow) {
    const r = await fetch(this.url(path, shallow));
    if (!r.ok) throw new Error(`db ${r.status}`);
    return r.json();
  }
  async put(path, v) { await fetch(this.url(path), { method: 'PUT', body: JSON.stringify(v) }); }
  async post(path, v) { await fetch(this.url(path), { method: 'POST', body: JSON.stringify(v) }); }
  /** Faux si le même envoi a eu lieu il y a moins de [s] secondes. */
  async pause(key, s, now) {
    const path = `pushlog/${key}`, last = await this.get(path);
    if (typeof last === 'number' && now - last < s * 1000) return false;
    await this.put(path, now);
    return true;
  }
}

/* ---------- Jeton du joueur : signé par Google pour ce projet ---------- */

let keys = null, keysUntil = 0;
async function googleKeys() {
  if (keys && Date.now() < keysUntil) return keys;
  const r = await fetch('https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com');
  const age = /max-age=(\d+)/.exec(r.headers.get('Cache-Control') || '');
  keys = (await r.json()).keys;
  keysUntil = Date.now() + (age ? Number(age[1]) : 3600) * 1000;
  return keys;
}

const b64 = s => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(s.length / 4) * 4, '=')), c => c.charCodeAt(0));
const json64 = s => JSON.parse(new TextDecoder().decode(b64(s)));

async function verify(token) {
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  const head = json64(parts[0]), body = json64(parts[1]), now = Date.now() / 1000;
  if (head.alg !== 'RS256') return null;
  if (body.aud !== PROJECT || body.iss !== `https://securetoken.google.com/${PROJECT}`) return null;
  if (!body.sub || body.exp < now || body.iat > now + 300) return null;
  const jwk = (await googleKeys()).find(k => k.kid === head.kid);
  if (!jwk) return null;
  const key = await crypto.subtle.importKey('jwk', jwk, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
  const ok = await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, b64(parts[2]), new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
  return ok ? String(body.sub) : null;
}

/* ---------- Accès Google du compte de service ---------- */

let access_ = null, accessUntil = 0;
async function access(env) {
  if (access_ && Date.now() < accessUntil) return access_;
  const sa = JSON.parse(env.SA);
  const now = Math.floor(Date.now() / 1000);
  const enc = o => btoa(JSON.stringify(o)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
  const unsigned = `${enc({ alg: 'RS256', typ: 'JWT' })}.${enc({
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging https://www.googleapis.com/auth/firebase.database https://www.googleapis.com/auth/userinfo.email',
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600,
  })}`;
  const pem = sa.private_key.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const key = await crypto.subtle.importKey('pkcs8', Uint8Array.from(atob(pem), c => c.charCodeAt(0)), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned)));
  const jwt = `${unsigned}.${btoa(String.fromCharCode(...sig)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_')}`;
  const r = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `grant_type=${encodeURIComponent('urn:ietf:params:oauth:grant-type:jwt-bearer')}&assertion=${jwt}`,
  });
  const t = await r.json();
  if (!t.access_token) throw new Error('google');
  access_ = t.access_token;
  accessUntil = Date.now() + (t.expires_in - 120) * 1000;
  return access_;
}
