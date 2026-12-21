import crypto from 'node:crypto';
import { promisify } from 'node:util';
import { DatabaseSync } from 'node:sqlite';

import express from 'express';
import rateLimit from 'express-rate-limit';
import jwt from 'jsonwebtoken';
import nodemailer from 'nodemailer';

const scrypt = promisify(crypto.scrypt);

// ------------------------------------------------------------------ config

const env = process.env;
const PORT = Number(env.PORT ?? 3000);
const HOST = env.HOST ?? '0.0.0.0';
const PROD = env.NODE_ENV === 'production';

const CODE_LENGTH = 6;
const CODE_TTL_MS = 10 * 60 * 1000;
const RESEND_COOLDOWN_MS = 30 * 1000; // keep in sync with the app's resend timer
const MAX_CODE_ATTEMPTS = 5;
const SESSION_TTL = '7d';

let JWT_SECRET = env.JWT_SECRET;
if (!JWT_SECRET) {
  if (PROD) {
    console.error('JWT_SECRET must be set when NODE_ENV=production.');
    process.exit(1);
  }
  JWT_SECRET = crypto.randomBytes(32).toString('hex');
  console.warn('[dev] JWT_SECRET not set. Using a random one; sessions reset on restart.');
}

const smtpConfigured = Boolean(env.SMTP_HOST);
const transporter = smtpConfigured
  ? nodemailer.createTransport({
      host: env.SMTP_HOST,
      port: Number(env.SMTP_PORT ?? 587),
      secure: env.SMTP_SECURE === 'true',
      auth: env.SMTP_USER ? { user: env.SMTP_USER, pass: env.SMTP_PASS } : undefined,
    })
  : null;

// ---------------------------------------------------------------- database

const db = new DatabaseSync(env.DB_PATH ?? 'duet.db');
db.exec(`
  PRAGMA journal_mode = WAL;
  CREATE TABLE IF NOT EXISTS users (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    email          TEXT NOT NULL UNIQUE,
    name           TEXT,
    password_hash  TEXT NOT NULL,
    email_verified INTEGER NOT NULL DEFAULT 0,
    created_at     INTEGER NOT NULL
  );
  CREATE TABLE IF NOT EXISTS otp_codes (
    email      TEXT PRIMARY KEY,
    code_hash  TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    attempts   INTEGER NOT NULL DEFAULT 0,
    sent_at    INTEGER NOT NULL
  );
`);

const findUserByEmail = db.prepare('SELECT * FROM users WHERE email = ?');
const findUserById = db.prepare('SELECT * FROM users WHERE id = ?');
const insertUser = db.prepare(
  'INSERT INTO users (email, name, password_hash, created_at) VALUES (?, ?, ?, ?)',
);
const markVerified = db.prepare('UPDATE users SET email_verified = 1 WHERE email = ?');

const findOtp = db.prepare('SELECT * FROM otp_codes WHERE email = ?');
const upsertOtp = db.prepare(`
  INSERT INTO otp_codes (email, code_hash, expires_at, attempts, sent_at)
  VALUES (?, ?, ?, 0, ?)
  ON CONFLICT(email) DO UPDATE SET
    code_hash = excluded.code_hash,
    expires_at = excluded.expires_at,
    attempts = 0,
    sent_at = excluded.sent_at
`);
const bumpAttempts = db.prepare('UPDATE otp_codes SET attempts = attempts + 1 WHERE email = ?');
const deleteOtp = db.prepare('DELETE FROM otp_codes WHERE email = ?');
const purgeOtps = db.prepare('DELETE FROM otp_codes WHERE expires_at < ?');

setInterval(() => purgeOtps.run(Date.now()), 10 * 60 * 1000).unref();

// ----------------------------------------------------------------- helpers

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const normEmail = (v) => String(v ?? '').trim().toLowerCase();
const isEmail = (v) => v.length <= 254 && EMAIL_RE.test(v);
const wrap = (fn) => (req, res, next) => fn(req, res, next).catch(next);

async function hashPassword(password) {
  const salt = crypto.randomBytes(16);
  const key = await scrypt(password, salt, 64);
  return `${salt.toString('hex')}:${key.toString('hex')}`;
}

async function checkPassword(password, stored) {
  const [saltHex, keyHex] = stored.split(':');
  const expected = Buffer.from(keyHex, 'hex');
  const key = await scrypt(password, Buffer.from(saltHex, 'hex'), expected.length);
  return crypto.timingSafeEqual(key, expected);
}

// Compared against when the email is unknown, so timing doesn't reveal it.
const DUMMY_HASH = await hashPassword('not-a-real-password');

const generateCode = () =>
  String(crypto.randomInt(0, 10 ** CODE_LENGTH)).padStart(CODE_LENGTH, '0');

const hashCode = (email, code) =>
  crypto.createHmac('sha256', JWT_SECRET).update(`${email}:${code}`).digest('hex');

const publicUser = (u) => ({
  id: u.id,
  email: u.email,
  name: u.name,
  emailVerified: u.email_verified === 1,
  createdAt: u.created_at,
});

const signToken = (u) =>
  jwt.sign({ sub: String(u.id) }, JWT_SECRET, { algorithm: 'HS256', expiresIn: SESSION_TTL });

async function sendCodeEmail(email, code) {
  if (!transporter) throw new Error('SMTP is not configured');
  await transporter.sendMail({
    from: env.MAIL_FROM ?? env.SMTP_USER,
    to: email,
    subject: `Your Duet code: ${code}`,
    text:
      `Your Duet verification code is ${code}.\n` +
      `It expires in ${CODE_TTL_MS / 60000} minutes. If you didn't ask for it, you can ignore this email.`,
    html:
      `<p>Your Duet verification code is</p>` +
      `<p style="font-size:30px;font-weight:700;letter-spacing:6px;margin:8px 0">${code}</p>` +
      `<p>It expires in ${CODE_TTL_MS / 60000} minutes. If you didn't ask for it, you can ignore this email.</p>`,
  });
}

function requireAuth(req, _res, next) {
  const header = req.get('authorization') ?? '';
  const token = header.startsWith('Bearer ') ? header.slice(7) : '';
  try {
    const payload = jwt.verify(token, JWT_SECRET, { algorithms: ['HS256'] });
    const user = findUserById.get(Number(payload.sub));
    if (!user) throw new Error('unknown user');
    req.user = user;
    next();
  } catch {
    next(new HttpError(401, 'Session expired. Please log in again.'));
  }
}

const limiter = (limit, windowMinutes = 15) =>
  rateLimit({
    windowMs: windowMinutes * 60 * 1000,
    limit,
    standardHeaders: true,
    legacyHeaders: false,
    message: { error: 'Too many requests. Please try again later.' },
  });

// ------------------------------------------------------------------ routes

const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '10kb' }));

app.get('/health', (_req, res) => res.json({ ok: true }));

app.post(
  '/auth/register',
  limiter(20),
  wrap(async (req, res) => {
    const email = normEmail(req.body?.email);
    const password = String(req.body?.password ?? '');
    const name = String(req.body?.name ?? '').trim().slice(0, 80) || null;

    if (!isEmail(email)) throw new HttpError(400, 'Enter a valid email address.');
    if (password.length < 8 || password.length > 128) {
      throw new HttpError(400, 'Use a password of 8 to 128 characters.');
    }
    if (findUserByEmail.get(email)) {
      throw new HttpError(409, 'An account with this email already exists.');
    }

    let id;
    try {
      id = Number(insertUser.run(email, name, await hashPassword(password), Date.now()).lastInsertRowid);
    } catch (err) {
      if (String(err.message).includes('UNIQUE')) {
        throw new HttpError(409, 'An account with this email already exists.');
      }
      throw err;
    }
    const user = findUserById.get(id);
    res.status(201).json({ user: publicUser(user), token: signToken(user) });
  }),
);

app.post(
  '/auth/login',
  limiter(20),
  wrap(async (req, res) => {
    const email = normEmail(req.body?.email);
    const password = String(req.body?.password ?? '').slice(0, 128);
    const user = findUserByEmail.get(email);
    const ok = await checkPassword(password, user?.password_hash ?? DUMMY_HASH);
    if (!user || !ok) throw new HttpError(401, 'Incorrect email or password.');
    res.json({ user: publicUser(user), token: signToken(user) });
  }),
);

app.post(
  '/auth/send-code',
  limiter(15),
  wrap(async (req, res) => {
    const email = normEmail(req.body?.email);
    if (!isEmail(email)) throw new HttpError(400, 'Enter a valid email address.');

    const now = Date.now();
    const existing = findOtp.get(email);
    if (existing && now - existing.sent_at < RESEND_COOLDOWN_MS) {
      const wait = Math.ceil((RESEND_COOLDOWN_MS - (now - existing.sent_at)) / 1000);
      throw new HttpError(429, `Please wait ${wait}s before requesting another code.`);
    }

    const code = generateCode();
    upsertOtp.run(email, hashCode(email, code), now + CODE_TTL_MS, now);
    try {
      await sendCodeEmail(email, code);
    } catch (err) {
      deleteOtp.run(email);
      console.error('[mail] send failed:', err.message);
      throw new HttpError(502, "Couldn't send the email. Try again in a moment.");
    }
    res.json({ ok: true, expiresInSeconds: CODE_TTL_MS / 1000 });
  }),
);

app.post(
  '/auth/verify-code',
  limiter(40),
  wrap(async (req, res) => {
    const email = normEmail(req.body?.email);
    const code = String(req.body?.code ?? '');
    if (!isEmail(email) || !/^\d{6}$/.test(code)) {
      return res.json({ valid: false, reason: 'wrong' });
    }

    const row = findOtp.get(email);
    if (!row || row.expires_at < Date.now()) {
      if (row) deleteOtp.run(email);
      return res.json({ valid: false, reason: 'expired' });
    }
    if (row.attempts >= MAX_CODE_ATTEMPTS) {
      throw new HttpError(429, 'Too many wrong codes. Request a new one.');
    }

    const given = Buffer.from(hashCode(email, code), 'hex');
    const wanted = Buffer.from(row.code_hash, 'hex');
    if (!crypto.timingSafeEqual(given, wanted)) {
      bumpAttempts.run(email);
      return res.json({ valid: false, reason: 'wrong' });
    }

    deleteOtp.run(email);
    markVerified.run(email); // no-op when there is no account for this email
    res.json({ valid: true });
  }),
);

app.get('/auth/me', requireAuth, (req, res) => {
  res.json({ user: publicUser(req.user) });
});

// ------------------------------------------------------------------ social login
const BASE = env.PUBLIC_URL ?? `http://localhost:${PORT}`;
const PROVIDERS = {
  google: ['https://accounts.google.com/o/oauth2/v2/auth', 'https://oauth2.googleapis.com/token', 'openid email profile'],
  facebook: ['https://www.facebook.com/dialog/oauth', 'https://graph.facebook.com/oauth/access_token', 'email public_profile'],
  github: ['https://github.com/login/oauth/authorize', 'https://github.com/login/oauth/access_token', 'read:user user:email'],
  twitter: ['https://x.com/i/oauth2/authorize', 'https://api.x.com/2/oauth2/token', 'users.read tweet.read users.email'],
};
const pending = new Map();
const creds = (p) => [env[`${p.toUpperCase()}_ID`], env[`${p.toUpperCase()}_SECRET`]];
const getJson = async (url, init) => {
  const r = await fetch(url, init);
  if (!r.ok) throw new Error(`${url} -> ${r.status}`);
  return r.json();
};

async function profile(p, token) {
  const h = { headers: { Authorization: `Bearer ${token}`, 'User-Agent': 'duet', Accept: 'application/json' } };
  if (p === 'google') {
    const u = await getJson('https://openidconnect.googleapis.com/v1/userinfo', h);
    return { email: u.email_verified && u.email, name: u.name };
  }
  if (p === 'facebook') return getJson('https://graph.facebook.com/me?fields=name,email', h);
  if (p === 'github') {
    const u = await getJson('https://api.github.com/user', h);
    const all = await getJson('https://api.github.com/user/emails', h);
    return { email: all.find((e) => e.primary && e.verified)?.email, name: u.name ?? u.login };
  }
  const { data } = await getJson('https://api.x.com/2/users/me?user.fields=confirmed_email', h);
  return { email: data.confirmed_email, name: data.name };
}

app.get('/auth/oauth/:p', limiter(30), (req, res) => {
  const { p } = req.params;
  if (!Object.hasOwn(PROVIDERS, p) || !creds(p)[0]) return res.redirect('duet://auth?error=not_configured');
  for (const [k, v] of pending) if (v.exp < Date.now()) pending.delete(k);
  const state = crypto.randomBytes(16).toString('hex');
  const verifier = crypto.randomBytes(32).toString('base64url');
  pending.set(state, { p, verifier, exp: Date.now() + CODE_TTL_MS });
  res.redirect(`${PROVIDERS[p][0]}?${new URLSearchParams({
    client_id: creds(p)[0], redirect_uri: `${BASE}/auth/oauth/${p}/callback`, response_type: 'code',
    scope: PROVIDERS[p][2], state, code_challenge_method: 'S256',
    code_challenge: crypto.createHash('sha256').update(verifier).digest('base64url'),
  })}`);
});

app.get('/auth/oauth/:p/callback', wrap(async (req, res) => {
  const { p } = req.params;
  const saved = pending.get(String(req.query.state));
  pending.delete(String(req.query.state));
  try {
    if (!saved || saved.p !== p || saved.exp < Date.now() || !req.query.code) throw new Error('bad state');
    const [id, secret] = creds(p);
    const body = new URLSearchParams({
      grant_type: 'authorization_code', code: String(req.query.code), code_verifier: saved.verifier,
      redirect_uri: `${BASE}/auth/oauth/${p}/callback`, client_id: id,
    });
    const headers = { Accept: 'application/json' };
    if (p === 'twitter') headers.Authorization = `Basic ${Buffer.from(`${id}:${secret}`).toString('base64')}`;
    else body.set('client_secret', secret);
    const { access_token } = await getJson(PROVIDERS[p][1], { method: 'POST', headers, body });
    const me = await profile(p, access_token);
    if (!me.email) return res.redirect('duet://auth?error=no_email');
    const email = normEmail(me.email);
    const random = await hashPassword(crypto.randomBytes(32).toString('hex'));
    if (!findUserByEmail.get(email)) insertUser.run(email, me.name ?? null, random, Date.now());
    // An unverified password account may belong to someone else: drop that password.
    db.prepare('UPDATE users SET password_hash = ?, email_verified = 1 WHERE email = ? AND email_verified = 0').run(random, email);
    res.redirect(`duet://auth?token=${signToken(findUserByEmail.get(email))}`);
  } catch (err) {
    console.error('[oauth]', err.message);
    res.redirect('duet://auth?error=failed');
  }
}));

app.use((_req, res) => res.status(404).json({ error: 'Not found.' }));

// eslint-disable-next-line no-unused-vars
app.use((err, _req, res, _next) => {
  if (err instanceof HttpError) return res.status(err.status).json({ error: err.message });
  if (err?.type === 'entity.parse.failed' || err?.type === 'entity.too.large') {
    return res.status(400).json({ error: 'Invalid request.' });
  }
  console.error(err);
  res.status(500).json({ error: 'Something went wrong on our side.' });
});

app.listen(PORT, HOST, () => {
  console.log(`Duet auth server listening on http://${HOST}:${PORT}`);
  if (!smtpConfigured) console.warn('SMTP_HOST missing: OTP emails will fail.');
});
