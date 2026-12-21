
// Supabase browser-safe Project URL + anon/publishable key only.
const SUPABASE_URL = 'https://kskrxordunaaiaclzrbs.supabase.co';
const SUPABASE_ANON_KEY = 'sb_publishable_QOZvr_-zMisIO_WP6RP7cg_NCQEcWfG';


const configured = SUPABASE_URL.startsWith('https://') && !SUPABASE_URL.includes('YOUR_') && !SUPABASE_ANON_KEY.includes('YOUR_');
const BUCKET = 'couple-media';
const MAX_BYTES = 50 * 1024 * 1024;
const MAX_VOICE_MS = 5 * 60 * 1000;
const SESSION_KEY = 'our-little-space-session-v1';
const MY_TZ = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || null; } catch { return null; } })();
const $ = id => document.getElementById(id);

let createClient, anon, client, session = null, state = null, stateAt = 0;
let polling = false, lastCreated = null, lastDay = '', lastMsgPoll = 0, lastStatePoll = 0, tickTimer = null;
let stickBottom = true, unread = 0, toastTimer, currentAudio = null;
const seen = new Set(), urlCache = new Map();

/* ---------- small helpers ---------- */
function showView(id) { ['auth-view', 'pair-view', 'recover-view', 'chat-view'].forEach(v => $(v).classList.toggle('hidden', v !== id)); $('leave-device').classList.toggle('hidden', id !== 'chat-view'); document.body.classList.toggle('in-chat', id === 'chat-view'); }
function notify(msg) { const e = $('toast'); e.textContent = msg; e.classList.add('show'); clearTimeout(toastTimer); toastTimer = setTimeout(() => e.classList.remove('show'), 3200); }
function setMessage(id, msg) { $(id).textContent = msg; }
function el(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
function formatTime(v) { return new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(new Date(v)); }
function dayKey(v) { const d = new Date(v); return d.getFullYear() + '-' + d.getMonth() + '-' + d.getDate(); }
function formatDay(v) { const d = new Date(v), n = new Date(); const y = new Date(n); y.setDate(n.getDate() - 1); if (d.toDateString() === n.toDateString()) return 'Today'; if (d.toDateString() === y.toDateString()) return 'Yesterday'; return new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' }).format(d); }
function fmtDur(ms) { const s = Math.max(0, Math.round((ms || 0) / 1000)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); }
function saveSession(d) { const { recovery_code, invite_code, ...rest } = d; session = rest; localStorage.setItem(SESSION_KEY, JSON.stringify(rest)); }
function clearSession() { session = null; state = null; client = null; stopLoop(); seen.clear(); lastCreated = null; lastDay = ''; unread = 0; document.title = 'Our Little Space ♡'; localStorage.removeItem(SESSION_KEY); }
function validSession(s) { return s && s.room_id && s.member_id && s.member_token && s.display_name; }
function friendlyError(err) {
  const m = (err && (err.message || err.error_description)) || String(err || '');
  if (/row-level security|policy|unauthorized|not authorized|403/i.test(m)) return 'Media storage refused the file. Make sure the whole supabase-schema.sql was run (see README).';
  if (/payload too large|exceeds|413|too large/i.test(m)) return 'That file is too big (50 MB max).';
  if (/failed to fetch|network/i.test(m)) return 'Network problem — please try again.';
  return m || 'Something went wrong.';
}
function extFor(type) {
  const t = (type || '').split(';')[0];
  return ({ 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif', 'image/heic': 'heic', 'image/heif': 'heif', 'video/mp4': 'mp4', 'video/quicktime': 'mov', 'video/webm': 'webm', 'video/x-m4v': 'm4v', 'audio/webm': 'webm', 'audio/mp4': 'm4a', 'audio/ogg': 'ogg', 'audio/mpeg': 'mp3', 'audio/wav': 'wav' })[t] || (t.split('/')[1] || 'bin').replace(/[^a-z0-9]/gi, '').slice(0, 5) || 'bin';
}

/* ---------- start-up ---------- */
async function init() {
  if (!configured) { showView('auth-view'); setMessage('entry-message', 'First, connect your free Supabase project in app.js.'); return; }
  try { const mod = await import('https://esm.sh/@supabase/supabase-js@2'); createClient = mod.createClient; }
  catch { showView('auth-view'); setMessage('entry-message', 'Could not load the Supabase library. Check your internet connection and open the app through a web server (not by double-clicking the file).'); return; }
  anon = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
  try {
    const saved = JSON.parse(localStorage.getItem(SESSION_KEY) || 'null');
    if (validSession(saved)) { session = saved; await openSavedRoom(); } else showView('auth-view');
  } catch { showView('auth-view'); }
}
// The member token travels in a header so the private storage policy can verify it.
function connect() {
  client = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false }, global: { headers: { 'x-member-token': session.member_token } } });
}
const rpcArgs = (extra = {}) => ({ p_room_id: session.room_id, p_member_token: session.member_token, ...extra });

$('create-room-form').addEventListener('submit', async e => {
  e.preventDefault(); const name = $('create-name').value.trim(); if (!name) return;
  if (!anon) { setMessage('entry-message', 'Not connected yet: put your Supabase URL and anon key in app.js, then reload.'); return; }
  const btn = $('create-room'); btn.disabled = true; setMessage('entry-message', 'Making your little space…');
  try {
    const { data, error } = await anon.rpc('create_couple_room', { p_display_name: name, p_timezone: MY_TZ }); if (error) throw error;
    saveSession({ ...data, display_name: name }); const rc = data.recovery_code; await openSavedRoom(); showRecovery(rc);
  } catch (err) { setMessage('entry-message', err.message || 'Could not create your space.'); } finally { btn.disabled = false; }
});
$('join-form').addEventListener('submit', async e => {
  e.preventDefault();
  if (!anon) { setMessage('pair-message', 'Not connected yet: put your Supabase URL and anon key in app.js, then reload.'); return; }
  const code = $('invite-code').value.trim().toUpperCase(), name = $('join-name').value.trim();
  if (code.length < 8 || !name) { setMessage('pair-message', 'Enter your one-time code and a nickname first.'); return; }
  const btn = $('join-button'); btn.disabled = true; setMessage('pair-message', 'Finding your person…');
  try {
    const { data, error } = await anon.rpc('join_couple_room', { p_invite_code: code, p_display_name: name, p_timezone: MY_TZ }); if (error) throw error;
    saveSession({ ...data, display_name: name }); const rc = data.recovery_code; await openSavedRoom(); showRecovery(rc);
  } catch (err) { setMessage('pair-message', err.message || 'That code could not be used.'); } finally { btn.disabled = false; }
});

async function openSavedRoom() {
  connect();
  const ok = await refreshState(true);
  if (!ok) { clearSession(); showView('auth-view'); setMessage('entry-message', 'This saved room could not be opened. Create a new space or join with a code.'); return; }
  $('messages').innerHTML = ''; seen.clear(); lastCreated = null; lastDay = '';
  showView('chat-view'); await pollMessages(true); startLoop();
}

/* ---------- state: presence, status, dates, distance ---------- */
async function refreshState(first = false) {
  if (!session) return false;
  lastStatePoll = Date.now();
  const { data, error } = await client.rpc('couple_state', rpcArgs({ p_timezone: MY_TZ }));
  if (error || !data) {
    if (!first && /not authorized/i.test(error?.message || '')) deauthorize();
    return false;
  }
  state = data; stateAt = Date.now(); renderState(); return true;
}
function deauthorize() { clearSession(); showView('auth-view'); setMessage('entry-message', 'This device is no longer authorized for the room.'); }

function tzOffset(tz, d = new Date()) {
  try {
    const f = new Intl.DateTimeFormat('en-US', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', second: 'numeric' });
    const p = Object.fromEntries(f.formatToParts(d).map(x => [x.type, x.value]));
    return Math.round((Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(d.getTime() / 1000) * 1000) / 60000);
  } catch { return null; }
}
function haversineKm(a, b, c, d) { const r = x => x * Math.PI / 180, R = 6371; const dl = r(c - a), dn = r(d - b); const h = Math.sin(dl / 2) ** 2 + Math.cos(r(a)) * Math.cos(r(c)) * Math.sin(dn / 2) ** 2; return 2 * R * Math.asin(Math.sqrt(h)); }
function parseDate(s) { if (!s) return null; const [y, m, d] = s.split('-').map(Number); return new Date(y, m - 1, d); }
function today0() { const n = new Date(); return new Date(n.getFullYear(), n.getMonth(), n.getDate()); }
function ago(ms) { const m = Math.round(ms / 60000); if (m < 1) return 'just now'; if (m < 60) return m + ' min ago'; const h = Math.round(m / 60); if (h < 24) return h + ' h ago'; return Math.round(h / 24) + ' d ago'; }

function renderState() {
  if (!state) return;
  const me = state.me, p = state.partner;
  $('partner-name').textContent = p?.name || 'Waiting for your person';
  $('partner-avatar').textContent = p?.name ? p.name.slice(0, 1).toUpperCase() : '♡';
  const title = $('chat-title'); title.textContent = ''; title.append(document.createTextNode(`${me.name} & ${p?.name || 'your person'} `), el('span', '', '♡'));
  $('room-code').textContent = state.invite_code || ''; $('invite-box').classList.toggle('hidden', !state.invite_code);
  if (document.activeElement !== $('status-text')) $('status-text').value = me.status_text || '';
  document.querySelectorAll('#status-chips button').forEach(b => b.classList.toggle('on', b.dataset.e === me.status_emoji));
  $('share-location').textContent = me.lat != null ? '📍 Stop sharing my location' : '📍 Share my approximate location';
  renderLive();
}
// Parts that change with the clock, refreshed every second without touching the server.
function renderLive() {
  if (!state) return;
  const p = state.partner, me = state.me;
  let presence = 'waiting for them to join', online = false;
  if (p?.last_seen_at) {
    const age = new Date(state.server_time) - new Date(p.last_seen_at) + (Date.now() - stateAt);
    online = age < 45000;
    presence = online ? 'online now' : 'last seen ' + ago(age);
  }
  const pp = $('partner-presence'); pp.textContent = ''; pp.append(el('i', 'presence-dot' + (online ? ' on' : '')), document.createTextNode(presence));
  let sub = presence;
  const tEl = $('partner-time');
  if (p?.timezone) {
    const now = new Date();
    let t = ''; try { t = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit', timeZone: p.timezone }).format(now); } catch { }
    const hr = (() => { try { return Number(new Intl.DateTimeFormat('en-GB', { hour: 'numeric', hourCycle: 'h23', timeZone: p.timezone }).format(now)); } catch { return 12; } })();
    const icon = hr >= 22 || hr < 6 ? '🌙' : hr < 12 ? '☀️' : hr < 18 ? '🌤️' : '🌆';
    const a = tzOffset(p.timezone), b = tzOffset(me.timezone || MY_TZ);
    let diff = 'same time as you';
    if (a != null && b != null && a !== b) { const d = a - b, h = Math.floor(Math.abs(d) / 60), m = Math.abs(d) % 60; diff = `${h}h${m ? ' ' + m + 'm' : ''} ${d > 0 ? 'ahead of' : 'behind'} you`; }
    tEl.textContent = `${icon} ${t} there · ${diff}`; sub += ` · ${t} there`;
  } else tEl.textContent = '';
  const ps = $('partner-status'), st = p ? `${p.status_emoji || ''} ${p.status_text || ''}`.trim() : '';
  ps.textContent = st; ps.classList.toggle('hidden', !st);
  if (st) sub += ' · ' + st;
  $('head-sub').textContent = p ? sub : 'Share your code and wait for your person ♡';

  const since = parseDate(state.together_since);
  $('days-together').textContent = since ? Math.max(0, Math.round((today0() - since) / 864e5) + 1).toLocaleString() : '—';
  const meet = parseDate(state.next_meet_at); let cd = '—', cl = 'until we meet';
  if (meet) { const d = Math.round((meet - today0()) / 864e5); if (d > 0) { cd = String(d); cl = (d === 1 ? 'day until ' : 'days until ') + (state.next_meet_label || 'we meet'); } else if (d === 0) { cd = '🎉'; cl = 'we meet today!'; } }
  $('countdown-days').textContent = cd; $('countdown-label').textContent = cl;

  const dt = $('distance-text');
  if (me.lat != null && p?.lat != null) { const km = Math.max(10, Math.round(haversineKm(me.lat, me.lng, p.lat, p.lng) / 10) * 10); dt.textContent = `≈ ${km.toLocaleString()} km apart`; }
  else if (me.lat != null) dt.textContent = 'Waiting for your person to share too';
  else if (p?.lat != null) dt.textContent = 'Your person shared theirs — share yours to see the distance';
  else dt.textContent = 'Not shared yet (approximate only, ~10 km)';
}

$('status-chips').addEventListener('click', e => { const b = e.target.closest('button'); if (!b) return; const on = b.classList.contains('on'); document.querySelectorAll('#status-chips button').forEach(x => x.classList.remove('on')); if (!on) b.classList.add('on'); });
$('save-status').addEventListener('click', async () => {
  const emoji = document.querySelector('#status-chips button.on')?.dataset.e || '';
  const { error } = await client.rpc('set_my_status', rpcArgs({ p_emoji: emoji, p_text: $('status-text').value, p_lat: state?.me?.lat ?? null, p_lng: state?.me?.lng ?? null }));
  if (error) return notify(friendlyError(error)); notify('Status updated ♡'); refreshState();
});
$('share-location').addEventListener('click', async () => {
  const emoji = state?.me?.status_emoji || '', text = state?.me?.status_text || '';
  if (state?.me?.lat != null) { const { error } = await client.rpc('set_my_status', rpcArgs({ p_emoji: emoji, p_text: text, p_lat: null, p_lng: null })); if (error) return notify(friendlyError(error)); notify('Location sharing stopped'); return refreshState(); }
  if (!navigator.geolocation) return notify('Location is not available on this device.');
  notify('Asking for your location…');
  navigator.geolocation.getCurrentPosition(async pos => {
    const { error } = await client.rpc('set_my_status', rpcArgs({ p_emoji: emoji, p_text: text, p_lat: pos.coords.latitude, p_lng: pos.coords.longitude }));
    if (error) return notify(friendlyError(error)); notify('Shared (rounded to ~10 km) ♡'); refreshState();
  }, () => notify('Could not get your location.'), { timeout: 10000, maximumAge: 600000 });
});
$('edit-dates').addEventListener('click', () => { $('date-since').value = state?.together_since || ''; $('date-meet').value = state?.next_meet_at || ''; $('date-label').value = state?.next_meet_label || ''; $('dates-modal').classList.remove('hidden'); });
$('dates-cancel').addEventListener('click', () => $('dates-modal').classList.add('hidden'));
$('dates-save').addEventListener('click', async () => {
  const { error } = await client.rpc('set_room_dates', rpcArgs({ p_together_since: $('date-since').value || null, p_next_meet_at: $('date-meet').value || null, p_next_meet_label: $('date-label').value }));
  if (error) return notify(friendlyError(error)); $('dates-modal').classList.add('hidden'); notify('Saved ♡'); refreshState();
});
$('enable-notify').addEventListener('click', async () => {
  if (!('Notification' in window)) return notify('Notifications are not supported in this browser.');
  const r = await Notification.requestPermission(); notify(r === 'granted' ? 'Notifications on ♡' : 'Notifications are blocked in your browser settings.'); updateNotifyButton();
});
function updateNotifyButton() { $('enable-notify').classList.toggle('hidden', !('Notification' in window) || Notification.permission === 'granted'); }
$('open-side').addEventListener('click', () => $('chat-view').classList.add('show-side'));
$('close-side').addEventListener('click', () => $('chat-view').classList.remove('show-side'));

/* ---------- messages ---------- */
async function pollMessages(initial = false) {
  if (!session || polling) return; polling = true; lastMsgPoll = Date.now();
  try {
    const { data, error } = await client.rpc('get_couple_messages', rpcArgs({ p_after: initial ? null : lastCreated }));
    if (error) { if (/not authorized/i.test(error.message || '')) deauthorize(); else if (initial) notify('Could not load messages.'); return; }
    const fresh = (data || []).filter(m => !seen.has(m.id));
    if (initial && !fresh.length) { renderEmpty(); return; }
    if (!fresh.length) return;
    $('messages').querySelector('.empty-state')?.remove();
    const wasStuck = stickBottom || initial;
    for (const m of fresh) appendMessage(m);
    lastCreated = fresh[fresh.length - 1].created_at;
    if (wasStuck || fresh.some(m => m.sender_member_id === session.member_id)) scrollBottom();
    if (!initial) onIncoming(fresh.filter(m => m.sender_member_id !== session.member_id));
  } finally { polling = false; }
}
function renderEmpty() { $('messages').innerHTML = '<div class="empty-state"><span>♡</span><h3>Your story starts here</h3><p>Send the first little hello.</p></div>'; }
function scrollBottom() { const c = $('messages'); c.scrollTop = c.scrollHeight; stickBottom = true; }
$('messages').addEventListener('scroll', () => { const c = $('messages'); stickBottom = c.scrollHeight - c.scrollTop - c.clientHeight < 90; });

function appendMessage(m) {
  seen.add(m.id);
  const c = $('messages'), dk = dayKey(m.created_at);
  if (dk !== lastDay) { c.appendChild(el('div', 'day-divider', formatDay(m.created_at))); lastDay = dk; }
  const mine = m.sender_member_id === session.member_id;
  if (m.kind === 'nudge') { c.appendChild(el('div', 'nudge-pill', mine ? `💗 you sent a little “${m.body}”` : `💗 ${m.sender_name}: ${m.body}`)); return; }
  const row = el('div', 'message-row' + (mine ? ' mine' : '') + (m.kind !== 'text' ? ' media' : ''));
  row.appendChild(el('div', 'message-author', mine ? 'you' : m.sender_name));
  if (m.kind === 'image') row.appendChild(imageEl(m));
  else if (m.kind === 'video') row.appendChild(videoEl(m));
  else if (m.kind === 'audio') row.appendChild(voiceEl(m));
  if (m.kind === 'text' || m.body) row.appendChild(el('div', 'bubble' + (m.kind !== 'text' ? ' caption' : ''), m.body));
  row.appendChild(el('div', 'message-time', formatTime(m.created_at)));
  c.appendChild(row);
}
async function signed(path) {
  const hit = urlCache.get(path); if (hit && hit.exp > Date.now()) return hit.url;
  const { data, error } = await client.storage.from(BUCKET).createSignedUrl(path, 21600);
  if (error || !data) return null;
  urlCache.set(path, { url: data.signedUrl, exp: Date.now() + 21600e3 - 60e3 }); return data.signedUrl;
}
function imageEl(m) {
  const box = el('div', 'media-box loading'); const stick = stickBottom;
  signed(m.media_path).then(url => {
    if (!url) { box.className = 'media-box failed'; box.textContent = '📷 photo unavailable'; return; }
    const img = new Image(); img.alt = 'Photo'; img.loading = 'lazy';
    img.onload = () => { box.classList.remove('loading'); if (stick) scrollBottom(); };
    img.onerror = () => { box.className = 'media-box failed'; box.textContent = '📷 couldn’t display this photo'; };
    img.src = url; box.appendChild(img); box.addEventListener('click', () => openLightbox(url));
  });
  return box;
}
function videoEl(m) {
  const box = el('div', 'media-box video loading'); const stick = stickBottom;
  signed(m.media_path).then(url => {
    if (!url) { box.className = 'media-box failed'; box.textContent = '🎬 video unavailable'; return; }
    const v = document.createElement('video'); v.controls = true; v.playsInline = true; v.preload = 'metadata'; v.src = url;
    v.addEventListener('loadedmetadata', () => { box.classList.remove('loading'); if (stick) scrollBottom(); });
    v.addEventListener('error', () => { box.className = 'media-box failed'; box.textContent = '🎬 couldn’t play this video'; });
    v.addEventListener('play', () => { if (currentAudio) currentAudio.pause(); });
    box.appendChild(v);
  });
  return box;
}
function voiceEl(m) {
  const w = el('div', 'voice'), btn = el('button', 'voice-btn', '▶'), bar = el('div', 'voice-bar'), fill = el('span'), lab = el('span', 'voice-time', fmtDur(m.duration_ms));
  btn.type = 'button'; bar.appendChild(fill); w.append(btn, bar, lab); let audio = null;
  btn.addEventListener('click', async () => {
    if (!audio) {
      btn.disabled = true; const url = await signed(m.media_path); btn.disabled = false;
      if (!url) return notify('Could not load this voice note.');
      audio = new Audio(url);
      audio.addEventListener('timeupdate', () => { const d = audio.duration && isFinite(audio.duration) ? audio.duration : (m.duration_ms || 1) / 1000; fill.style.width = Math.min(100, audio.currentTime / d * 100) + '%'; lab.textContent = fmtDur(audio.currentTime * 1000); });
      audio.addEventListener('pause', () => btn.textContent = '▶');
      audio.addEventListener('play', () => btn.textContent = '❚❚');
      audio.addEventListener('ended', () => { fill.style.width = '0'; lab.textContent = fmtDur(m.duration_ms); btn.textContent = '▶'; });
      audio.addEventListener('error', () => { notify('Could not play this voice note.'); audio = null; btn.textContent = '▶'; });
    }
    if (audio.paused) { if (currentAudio && currentAudio !== audio) currentAudio.pause(); currentAudio = audio; audio.play().catch(() => notify('Tap again to play.')); } else audio.pause();
  });
  return w;
}
function openLightbox(url) { const c = $('lightbox-content'); c.textContent = ''; const img = new Image(); img.src = url; img.alt = 'Photo'; c.appendChild(img); $('lightbox').classList.remove('hidden'); }
$('lightbox').addEventListener('click', () => $('lightbox').classList.add('hidden'));
document.addEventListener('keydown', e => { if (e.key === 'Escape') { $('lightbox').classList.add('hidden'); closeMediaModal(); $('dates-modal').classList.add('hidden'); } });

/* ---------- incoming alerts ---------- */
function onIncoming(list) {
  if (!list.length) return;
  const last = list[list.length - 1];
  if (last.kind === 'nudge') { try { navigator.vibrate?.([120, 60, 120]); } catch { } }
  if (document.hidden) {
    unread += list.length; document.title = `(${unread}) Our Little Space ♡`;
    if ('Notification' in window && Notification.permission === 'granted') {
      const body = last.kind === 'text' || last.kind === 'nudge' ? last.body : last.kind === 'image' ? '📷 sent a photo' : last.kind === 'video' ? '🎬 sent a video' : '🎙️ sent a voice note';
      try { new Notification(last.sender_name + ' ♡', { body, tag: 'ols', icon: 'icon.svg' }); } catch { }
    }
  } else if (last.kind === 'nudge') notify(`${last.sender_name} is thinking of you 💗`);
}
document.addEventListener('visibilitychange', () => { if (!document.hidden) { unread = 0; document.title = 'Our Little Space ♡'; if (session) { pollMessages(); refreshState(); } } });

/* ---------- sending ---------- */
async function sendText(body, kind = 'text') {
  body = body.trim(); if ((!body && kind === 'text') || !session) return;
  const input = $('message-input'), btn = $('send-btn'); btn.disabled = true;
  const { error } = await client.rpc('send_couple_message', rpcArgs({ p_body: body, p_kind: kind }));
  btn.disabled = false;
  if (error) return notify(friendlyError(error));
  if (kind === 'text' && body === input.value.trim()) { input.value = ''; input.style.height = 'auto'; }
  scrollBottom(); await pollMessages();
}
async function sendMedia({ blob, type, kind, duration, caption }) {
  const clean = (type || '').split(';')[0]; // storage wants a plain mime type
  const path = `${session.room_id}/${crypto.randomUUID()}.${extFor(clean)}`;
  const up = await client.storage.from(BUCKET).upload(path, blob, { contentType: clean, cacheControl: '3600', upsert: false });
  if (up.error) throw up.error;
  const { error } = await client.rpc('send_couple_message', rpcArgs({ p_body: caption || '', p_kind: kind, p_media_path: path, p_media_type: clean, p_duration_ms: duration ?? null }));
  if (error) throw error;
  scrollBottom(); await pollMessages();
}
$('message-form').addEventListener('submit', e => { e.preventDefault(); sendText($('message-input').value); });
$('message-input').addEventListener('input', e => { e.target.style.height = 'auto'; e.target.style.height = Math.min(e.target.scrollHeight, 100) + 'px'; });
$('message-input').addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); sendText($('message-input').value); } });
document.querySelectorAll('[data-emoji]').forEach(b => b.addEventListener('click', () => sendText(b.dataset.emoji)));
document.querySelectorAll('[data-text]').forEach(b => b.addEventListener('click', () => sendText(b.dataset.text)));
$('nudge-button').addEventListener('click', () => sendText('thinking of you', 'nudge'));

/* ---------- photos & videos ---------- */
let queue = [], current = null, previewUrl = null, sendingMedia = false;
$('attach-btn').addEventListener('click', () => $('file-input').click());
$('file-input').addEventListener('change', e => { queue.push(...Array.from(e.target.files || [])); e.target.value = ''; if ($('media-modal').classList.contains('hidden')) nextFile(); });
function nextFile() {
  while (queue.length) {
    const f = queue.shift();
    const isImg = f.type.startsWith('image/'), isVid = f.type.startsWith('video/');
    if (!isImg && !isVid) { notify(`“${f.name}” isn’t a photo or video.`); continue; }
    if (f.size > MAX_BYTES) { notify(`“${f.name}” is over 50 MB. Trim it or send a shorter clip.`); continue; }
    current = f; showMediaModal(f, isVid); return;
  }
  closeMediaModal();
}
function showMediaModal(f, isVid) {
  if (previewUrl) URL.revokeObjectURL(previewUrl);
  previewUrl = URL.createObjectURL(f);
  const box = $('media-preview'); box.textContent = '';
  const node = isVid ? Object.assign(document.createElement('video'), { src: previewUrl, controls: true, playsInline: true, muted: true }) : Object.assign(new Image(), { src: previewUrl, alt: 'Preview' });
  box.appendChild(node); $('media-caption').value = '';
  $('media-count').textContent = queue.length ? `+${queue.length} more` : '';
  $('media-send').disabled = false; $('media-send').textContent = 'Send ♡'; $('media-modal').classList.remove('hidden');
}
function closeMediaModal() { if (sendingMedia) return; $('media-modal').classList.add('hidden'); $('media-preview').textContent = ''; if (previewUrl) { URL.revokeObjectURL(previewUrl); previewUrl = null; } current = null; }
$('media-cancel').addEventListener('click', () => { queue = []; closeMediaModal(); });
$('media-send').addEventListener('click', async () => {
  if (!current || sendingMedia) return; sendingMedia = true; $('media-send').disabled = true; $('media-send').textContent = 'Sending…';
  const f = current, caption = $('media-caption').value.trim();
  try {
    if (f.type.startsWith('image/')) { const p = await prepareImage(f); await sendMedia({ blob: p.blob, type: p.type, kind: 'image', caption }); }
    else await sendMedia({ blob: f, type: f.type || 'video/mp4', kind: 'video', caption });
    sendingMedia = false; nextFile();
  } catch (err) { sendingMedia = false; $('media-send').disabled = false; $('media-send').textContent = 'Try again'; notify(friendlyError(err)); }
});
async function prepareImage(file) {
  if (!/^image\/(jpeg|png|webp)$/.test(file.type)) return { blob: file, type: file.type || 'image/jpeg' };
  try {
    const bmp = await createImageBitmap(file, { imageOrientation: 'from-image' });
    const s = Math.min(1, 1920 / Math.max(bmp.width, bmp.height)), c = document.createElement('canvas');
    c.width = Math.round(bmp.width * s); c.height = Math.round(bmp.height * s); c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
    const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.85));
    if (blob && blob.size < file.size) return { blob, type: 'image/jpeg' };
  } catch { }
  return { blob: file, type: file.type };
}

/* ---------- voice notes ---------- */
let rec = null, recChunks = [], recStart = 0, recTimer = null, recStream = null, recCancelled = false;
$('mic-btn').addEventListener('click', startRecording);
async function startRecording() {
  if (rec) return;
  if (!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === 'undefined') return notify('Voice notes are not supported in this browser.');
  try { recStream = await navigator.mediaDevices.getUserMedia({ audio: true }); } catch { return notify('Please allow microphone access to record voice notes.'); }
  const mime = ['audio/webm;codecs=opus', 'audio/webm', 'audio/mp4', 'audio/ogg;codecs=opus'].find(t => MediaRecorder.isTypeSupported?.(t));
  try { rec = new MediaRecorder(recStream, mime ? { mimeType: mime } : undefined); } catch { stopStream(); return notify('Could not start recording.'); }
  recChunks = []; recCancelled = false;
  rec.ondataavailable = e => { if (e.data && e.data.size) recChunks.push(e.data); };
  rec.onstop = async () => {
    clearInterval(recTimer); const dur = Date.now() - recStart, type = rec.mimeType || mime || 'audio/webm'; stopStream(); rec = null; setRecUI(false);
    if (recCancelled || dur < 700 || !recChunks.length) { if (!recCancelled) notify('That was too short — try again.'); return; }
    const blob = new Blob(recChunks, { type });
    if (blob.size > MAX_BYTES) return notify('That voice note is too big.');
    notify('Sending voice note…');
    try { await sendMedia({ blob, type, kind: 'audio', duration: dur }); } catch (err) { notify(friendlyError(err)); }
  };
  rec.start(1000); recStart = Date.now(); setRecUI(true); $('rec-time').textContent = '0:00';
  recTimer = setInterval(() => { const d = Date.now() - recStart; $('rec-time').textContent = fmtDur(d); if (d >= MAX_VOICE_MS && rec?.state === 'recording') rec.stop(); }, 250);
}
function stopStream() { recStream?.getTracks().forEach(t => t.stop()); recStream = null; }
function setRecUI(on) { $('rec-bar').classList.toggle('hidden', !on); $('message-form').classList.toggle('hidden', on); }
$('rec-send').addEventListener('click', () => { if (rec?.state === 'recording') rec.stop(); });
$('rec-cancel').addEventListener('click', () => { recCancelled = true; if (rec?.state === 'recording') rec.stop(); });


/* ---------- recovery code ---------- */
let shownRecovery = '';
function showRecovery(code) {
  if (!code) return; shownRecovery = code;
  $('recovery-code-text').textContent = code; $('recovery-ack').checked = false; $('recovery-done').disabled = true; $('recovery-modal').classList.remove('hidden');
}
$('recovery-ack').addEventListener('change', e => { $('recovery-done').disabled = !e.target.checked; });
$('recovery-done').addEventListener('click', () => { $('recovery-modal').classList.add('hidden'); shownRecovery = ''; $('recovery-code-text').textContent = '----'; notify('All set ♡'); });
$('recovery-copy').addEventListener('click', async () => { try { await navigator.clipboard.writeText(shownRecovery); notify('Recovery code copied'); } catch { notify('Select the code and copy it by hand.'); } });
$('recovery-download').addEventListener('click', () => {
  const blob = new Blob([`Our Little Space recovery code\n\n${shownRecovery}\n\nKeep this private. Use "Use a recovery code" on the start screen to get back into your space.\n`], { type: 'text/plain' });
  const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = 'our-little-space-recovery-code.txt'; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 2000);
});
$('new-recovery').addEventListener('click', async () => {
  if (!confirm('Make a new recovery code? Your old one will stop working.')) return;
  const { data, error } = await client.rpc('new_recovery_code', rpcArgs()); if (error) return notify(friendlyError(error)); showRecovery(data);
});
$('show-recover').addEventListener('click', () => { showView('recover-view'); setMessage('recover-message', ''); });
$('back-entry-2').addEventListener('click', () => showView('auth-view'));
$('recover-form').addEventListener('submit', async e => {
  e.preventDefault();
  if (!anon) { setMessage('recover-message', 'Not connected yet: put your Supabase URL and anon key in app.js, then reload.'); return; }
  const btn = $('recover-button'); btn.disabled = true; setMessage('recover-message', 'Looking for your space…');
  try {
    const { data, error } = await anon.rpc('recover_access', { p_recovery_code: $('recover-code').value }); if (error) throw error;
    saveSession(data); const rc = data.recovery_code; await openSavedRoom(); if (session) { showRecovery(rc); } 
  } catch (err) { setMessage('recover-message', err.message || 'That recovery code could not be used.'); } finally { btn.disabled = false; }
});

/* ---------- loop, misc ---------- */
function startLoop() {
  stopLoop(); lastMsgPoll = lastStatePoll = Date.now(); updateNotifyButton();
  tickTimer = setInterval(() => {
    if (!session) return; const now = Date.now(), hid = document.hidden;
    if (now - lastMsgPoll >= (hid ? 10000 : 2500)) pollMessages();
    if (now - lastStatePoll >= (hid ? 30000 : 12000)) refreshState();
    renderLive();
  }, 1000);
}
function stopLoop() { if (tickTimer) { clearInterval(tickTimer); tickTimer = null; } }
$('copy-code').addEventListener('click', async () => { try { await navigator.clipboard.writeText($('room-code').textContent); notify('One-time code copied ♡'); } catch { notify('Your one-time code: ' + $('room-code').textContent); } });
$('leave-device').addEventListener('click', () => { if (confirm('Remove this room from this device? You will need your recovery code to get back in. Your partner and the messages will not be deleted.')) { clearSession(); showView('auth-view'); setMessage('entry-message', 'This device is no longer connected to your room.'); } });
$('show-join').addEventListener('click', () => { showView('pair-view'); setMessage('pair-message', ''); });
$('back-entry').addEventListener('click', () => showView('auth-view'));
$('lightbox-close').addEventListener('click', () => $('lightbox').classList.add('hidden'));
init();
