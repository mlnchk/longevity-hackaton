import { Game, LAYERS, rng } from './game.js';
import { Music, keyName } from './music.js';
import { StepDetector, SpeedModel, simCadence } from './motion.js';
import { World, THREE } from './world.js';

const $ = (id) => document.getElementById(id), body = document.body;
const params = location.hash.slice(1);
const ON_GLASSES = params === 'glasses';
const NAMES = ['Второе дыхание', 'Мокрый асфальт', 'Пять утра', 'Пустая набережная', 'Тёплый мост', 'Последний фонарь', 'Обратный ветер', 'Длинный вдох', 'Красный светофор', 'Чужой район', 'Ещё километр', 'Лёгкие ноги'];
const world = new World($('gl'));
const pct = (a, b) => Math.min(1, a / b);

let ctx, music, game, live = false, glasses = false, screen = 'menu', wake, replayTimer;
let samples = [], sampleT = 0, cadSum = 0, cadT = 0, pingT = 0, msgTimer, lastRecord;
const newSeed = () => (Math.random() * 2 ** 31) | 0;
let seed = newSeed();

/* ---------- Датчики ---------- */
const steps = new StepDetector(), model = new SpeedModel();
const look = { yaw: 0, pitch: -0.04, ty: 0, tp: -0.04 };
const quat = new THREE.Quaternion(), device = new THREE.Quaternion(), e = new THREE.Euler(), fwd = new THREE.Vector3();
const FLIP = new THREE.Quaternion(-Math.SQRT1_2, 0, 0, Math.SQRT1_2), Z = new THREE.Vector3(0, 0, 1), Y = new THREE.Vector3(0, 1, 0), tmp = new THREE.Quaternion();
let hasPose = false, baseYaw = null, motionSeen = false, geoWatch = null, stream = null, sensorsOn = false;

function onMotion(ev) {
  const a = ev.accelerationIncludingGravity;
  if (!a || a.x === null) return;
  motionSeen = true; steps.push(a.x, a.y, a.z, performance.now());
}
function onOrientation(ev) {
  if (ev.alpha === null) return;
  const r = Math.PI / 180, turn = (window.screen.orientation?.angle ?? window.orientation ?? 0) * r;
  e.set(ev.beta * r, ev.alpha * r, -ev.gamma * r, 'YXZ');
  device.setFromEuler(e).multiply(FLIP).multiply(tmp.setFromAxisAngle(Z, -turn));
  hasPose = true;
}
/** Курс бега = медленно сглаженное направление взгляда. Повернул голову на секунду - дорожка осталась на месте. */
function livePose(dt, speed) {
  if (!hasPose) return quat.identity();
  fwd.set(0, 0, -1).applyQuaternion(device);
  if (Math.hypot(fwd.x, fwd.z) > 0.35) {
    const yaw = Math.atan2(-fwd.x, -fwd.z);
    if (baseYaw === null) baseYaw = yaw;
    const diff = Math.atan2(Math.sin(yaw - baseYaw), Math.cos(yaw - baseYaw));
    baseYaw += diff * (1 - Math.exp(-dt / (speed > 0.5 ? 6 : 20)));
  }
  return quat.setFromAxisAngle(Y, -(baseYaw ?? 0)).multiply(device);
}
// На странице-артефакте Claude доступ к камере и датчикам сначала выдаёт сама страница.
let hostPerms = null;
if (window.claude?.use) window.claude.use('permissions').then((p) => { hostPerms = p; }, () => {});

async function startSensors() {
  // iOS: запрос должен идти первым прямо из обработчика клика.
  const ask = typeof DeviceMotionEvent !== 'undefined' && DeviceMotionEvent.requestPermission ? DeviceMotionEvent.requestPermission().catch(() => 'denied') : Promise.resolve('granted');
  const askO = typeof DeviceOrientationEvent !== 'undefined' && DeviceOrientationEvent.requestPermission ? DeviceOrientationEvent.requestPermission().catch(() => 'denied') : null;
  await ask; if (askO) await askO;
  if (hostPerms) { try { await hostPerms.request(ON_GLASSES ? ['motion'] : ['camera', 'motion']); } catch { /* ниже покажем, чего не хватает */ } }
  if (!sensorsOn) { addEventListener('devicemotion', onMotion); addEventListener('deviceorientation', onOrientation); sensorsOn = true; }
  const missing = [];
  if (!ON_GLASSES) {
    try {
      stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 } }, audio: false });
      $('cam').srcObject = stream; await $('cam').play().catch(() => {});
    } catch { missing.push('камеры'); }
  }
  if (navigator.geolocation) geoWatch = navigator.geolocation.watchPosition((p) => {
    const c = p.coords; model.onGps({ lat: c.latitude, lon: c.longitude, accuracy: c.accuracy, speed: c.speed }, performance.now());
  }, () => {}, { enableHighAccuracy: true, maximumAge: 1000 });
  await new Promise((r) => setTimeout(r, 900));
  if (!motionSeen) missing.push('датчика движения');
  return missing;
}
function stopSensors() {
  stream?.getTracks().forEach((t) => t.stop()); stream = null; $('cam').srcObject = null;
  if (geoWatch !== null) navigator.geolocation.clearWatch(geoWatch); geoWatch = null;
  wake?.release().catch(() => {}); wake = null;
}

/* ---------- Экран ---------- */
$('staff').innerHTML = LAYERS.map((l) => `<div style="--c:${l.color}"><i style="transform:scaleX(0)"></i><span>${l.name}</span></div>`).join('');
const rows = [...$('staff').children];
const show = (s) => { screen = s; body.dataset.screen = s; };
function say(text, ms = 2200) {
  $('msg').textContent = text; $('msg').classList.add('show'); clearTimeout(msgTimer);
  msgTimer = setTimeout(() => $('msg').classList.remove('show'), ms);
}
function layout() {
  const env = ON_GLASSES ? 'black' : live && stream ? 'cam' : live ? 'black' : 'sim';
  world.setMode(env, glasses, ON_GLASSES ? 20 : 60);
  const on = screen === 'run';
  body.classList.toggle('cam', env === 'cam' && on); body.classList.toggle('live', live);
  body.classList.toggle('black', ON_GLASSES); body.classList.toggle('tiny', on && (glasses || ON_GLASSES));
  $('lens').hidden = !(glasses && on);
  const b = ON_GLASSES ? { x: 0, y: 0, side: Math.min(innerWidth, innerHeight) } : world.box;
  for (const [k, v] of [['--bx', b.x], ['--by', b.y], ['--bs', b.side]]) body.style.setProperty(k, `${v}px`);
  Object.assign($('lens').style, { left: `${b.x}px`, top: `${b.y}px`, width: `${b.side}px`, height: `${b.side}px` });
  $('view').textContent = glasses ? 'Как в телефоне' : 'Как в очках'; $('view').hidden = ON_GLASSES;
}
addEventListener('resize', layout);

/* ---------- Ход пробежки ---------- */
function audio() {
  if (navigator.audioSession) navigator.audioSession.type = 'playback'; // iOS: играть и с выключенным звуком звонка
  ctx ??= new (window.AudioContext || window.webkitAudioContext)();
  ctx.resume(); return ctx;
}
async function start(real) {
  audio(); stopReplay(); $('note').textContent = '';
  if (real) {
    $('note').textContent = 'Включаю камеру и датчики...';
    const missing = await startSensors();
    if (!motionSeen) {
      stopSensors();
      $('note').textContent = `Нет доступа: ${missing.join(' и ')}. Открой страницу в Safari или Chrome на телефоне, разреши доступ и нажми ещё раз.`;
      return;
    }
    $('note').textContent = missing.length ? 'Камера недоступна, поэтому фон чёрный.' : '';
    baseYaw = null;
    wake = await navigator.wakeLock?.request('screen').catch(() => null);
  }
  live = real; glasses = false; seed = newSeed();
  game = new Game({ seed, preset: document.querySelector('[name=preset]:checked').value, curved: !real });
  music?.stop(); music = new Music(ctx, seed);
  samples = []; sampleT = cadSum = cadT = 0; $('sprint').hidden = true;
  show('run'); layout();
  say(real ? 'Беги. Телефон держи перед собой' : 'Собери красные ноты: включатся барабаны', 3600);
}
function handle(ev) {
  if (ev.type === 'catch') {
    const n = ev.note, d = n.s - game.s, x = game.localX(d, n.x);
    world.burst(x, n.y, d, n.layer, n.wild); music.catchNote(Math.max(-1, Math.min(1, x / 3)), n.wild);
    const row = rows[n.layer]; row.classList.remove('bump'); void row.offsetWidth; row.classList.add('bump');
    if (n.wild) { say(`Поймал взглядом: +${ev.value}`, 1400); navigator.vibrate?.(40); }
  } else if (ev.type === 'layer') { music.unlock(ev.layer); say(game.layers.every((l) => l.open) ? 'Трек собран целиком' : `Включились: ${LAYERS[ev.layer].name.toLowerCase()}`.replace('Включились: бас', 'Включился бас').replace('Включились: арпеджио', 'Включилось арпеджио').replace('Включились: мелодия', 'Включилась мелодия')); navigator.vibrate?.(80); }
  else if (ev.type === 'section') { music.section = ev.section; say('Новая часть трека'); }
  else if (ev.type === 'sprint') { $('msg').classList.remove('show'); $('sprint').hidden = false; }
  else if (ev.type === 'drop') { $('sprint').hidden = true; music.drop(); say('Дроп! Ноты за двоих', 2600); for (let i = 0; i < 5; i++) world.burst((i - 2) * 0.7, 1.3, 4, i, false); navigator.vibrate?.([60, 40, 120]); }
  else if (ev.type === 'sprintEnd') { $('sprint').hidden = true; music.setTension(0); say('Ничего, бежим дальше', 1500); }
}
const fmtPace = (v) => { if (v < 0.6) return '–'; const s = Math.round(1000 / v); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`; };
const fmtTime = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
function plural(n, one, few, many) { const a = n % 10, b = n % 100; return a === 1 && b !== 11 ? one : a > 1 && a < 5 && (b < 12 || b > 14) ? few : many; }

let hudT = 0, hinted = false;
function hud(dt, speed, cadence) {
  const sp = game.sprint;
  if (sp) {
    $('sprintBar').style.transform = `scaleX(${pct(sp.held, sp.need)})`;
    $('sprintText').textContent = speed >= sp.target ? 'Держи!' : `Ускорься до ${(sp.target * 3.6).toFixed(1).replace('.', ',')} км/ч`;
    music.setTension(pct(sp.held, sp.need));
  }
  const b = game.beacon(), off = b ? b.yaw - gaze.yaw : 0;
  $('arrow').hidden = !b || Math.abs(off) < 0.16; $('arrow').classList.toggle('left', off < 0);
  if (b && !hinted && Math.abs(off) > 0.16) { hinted = true; say(live ? 'Золотая нота сбоку: посмотри на неё' : 'Золотая нота сбоку: поверни взгляд стрелкой или мышью', 3200); }
  pingT -= dt; if (b && pingT <= 0 && speed > 0.3) { music.ping(Math.sin(off) * 2.2); pingT = 0.9; }
  if ((hudT += dt) < 0.12) return; hudT = 0;
  rows.forEach((r, i) => { const l = game.layers[i]; r.classList.toggle('on', l.open); r.firstChild.style.transform = `scaleX(${l.open ? 1 : pct(l.count, game.rules.need)})`; });
  $('points').textContent = game.score; $('unit').textContent = plural(game.score, 'нота', 'ноты', 'нот');
  $('dist').textContent = Math.round(game.s); $('pace').textContent = fmtPace(speed); $('cad').textContent = Math.round(cadence);
}

/* ---------- Пластинка ---------- */
function load() { try { return JSON.parse(localStorage.getItem('trek.records') || '[]'); } catch { return []; } }
function finish() {
  const open = game.layers.flatMap((l, i) => (l.open ? [i] : []));
  lastRecord = {
    seed, name: NAMES[Math.floor(rng(seed ^ 77)() * NAMES.length)], at: Date.now(), dist: Math.round(game.s), time: Math.round(game.moving), score: game.score,
    wild: game.wild, drops: game.drops, cadence: Math.round(cadT ? cadSum / cadT : 0), layers: open, section: game.section, samples: samples.filter((_, i) => i % Math.ceil(samples.length / 240 || 1) === 0),
  };
  if (lastRecord.dist >= 20) try { localStorage.setItem('trek.records', JSON.stringify([lastRecord, ...load()].slice(0, 12))); } catch { /* приватное окно */ }
  music.stop(); music = null; if (live) stopSensors(); live = false; glasses = false;
  record(lastRecord);
}
function record(r) {
  lastRecord = r; show('end'); layout();
  $('endName').textContent = r.name;
  $('endMeta').textContent = `${keyName(r.seed)}, ${r.layers.length} из 5 инструментов. ${r.layers.length === 5 ? 'Рисунок канавки повторяет твой темп.' : 'Остальные ждут на следующей пробежке.'}`;
  const st = [['Дистанция', r.dist >= 1000 ? `${(r.dist / 1000).toFixed(2).replace('.', ',')} км` : `${r.dist} м`], ['Время', fmtTime(r.time)], ['Темп', r.time ? fmtPace(r.dist / r.time) : '–'], ['Каденс', r.cadence || '–'], ['Ноты', r.score], ['Дропы', r.drops]];
  $('endStats').innerHTML = st.map(([k, v]) => `<div><dt>${k}</dt><dd>${v}</dd></div>`).join('');
  drawDisc($('disc'), r);
}
/** Канавка идёт от края к центру: волна = скорость, цвет = последний включённый инструмент. */
function drawDisc(c, r) {
  const g = c.getContext('2d'), R = c.width / 2, p = r.samples.length ? r.samples : [[0, 0, -1]];
  g.clearRect(0, 0, R * 2, R * 2); g.save(); g.translate(R, R);
  g.fillStyle = '#14121f'; g.beginPath(); g.arc(0, 0, R - 2, 0, 7); g.fill();
  g.strokeStyle = '#2a273b'; g.lineWidth = R / 260; for (let q = 0.4; q < 0.97; q += 0.018) { g.beginPath(); g.arc(0, 0, R * q, 0, 7); g.stroke(); }
  const turns = 9, N = 2600; g.lineWidth = R / 75; g.lineCap = 'round';
  let prev = null;
  for (let i = 0; i <= N; i++) {
    const u = i / N, k = u * (p.length - 1), s = p[Math.floor(k)], v = s[0], a = u * turns * Math.PI * 2 - Math.PI / 2;
    const rr = R * (0.94 - u * 0.52) + Math.sin(i * 0.55) * R * 0.0052 * v, x = Math.cos(a) * rr, y = Math.sin(a) * rr;
    if (prev) { g.strokeStyle = s[2] < 0 ? '#6d6880' : LAYERS[s[2]].color; g.beginPath(); g.moveTo(...prev); g.lineTo(x, y); g.stroke(); }
    prev = [x, y];
  }
  g.fillStyle = '#ffe9cf'; g.beginPath(); g.arc(0, 0, R * 0.33, 0, 7); g.fill();
  r.layers.forEach((l, i) => { g.fillStyle = LAYERS[l].color; g.fillRect(-R * 0.2, R * (-0.16 + i * 0.03), R * 0.4, R * 0.017); });
  g.fillStyle = '#2a1408'; g.textAlign = 'center'; g.font = `700 ${R * 0.085}px Unbounded, sans-serif`; g.fillText(r.dist >= 1000 ? `${(r.dist / 1000).toFixed(1).replace('.', ',')} км` : `${r.dist} м`, 0, R * 0.2);
  g.fillStyle = '#c9432c'; g.beginPath(); g.arc(0, 0, R * 0.028, 0, 7); g.fill(); g.restore();
}
function stopReplay() { if (!body.classList.contains('playing')) return; body.classList.remove('playing'); $('replay').textContent = 'Слушать'; clearTimeout(replayTimer); music?.stop(); music = null; }
function replay() {
  if (body.classList.contains('playing')) return stopReplay();
  music = new Music(audio(), lastRecord.seed, lastRecord.layers); music.section = lastRecord.section;
  music.setCadence(lastRecord.cadence || 120); music.bpm = music.targetBpm; music.setEffort(1);
  body.classList.add('playing'); $('replay').textContent = 'Стоп'; replayTimer = setTimeout(stopReplay, 90000);
}
function menu() {
  stopReplay(); show('menu'); live = false; glasses = false;
  game = new Game({ seed: 9, preset: 'run', curved: !ON_GLASSES }); game.gate = Infinity;
  game.layers.forEach((l, i) => { l.open = i < 3; }); layout();
  const list = load().filter((r) => Array.isArray(r?.layers) && Array.isArray(r.samples)); $('shelf').hidden = !list.length; $('records').replaceChildren(...list.map((r) => {
    const b = document.createElement('button'), c = document.createElement('canvas'); c.width = c.height = 224; drawDisc(c, r); b.append(c, r.name); b.onclick = () => record(r); return b;
  }));
}

/* ---------- Управление ---------- */
$('startSim').onclick = () => start(ON_GLASSES);
$('startPhone').onclick = () => start(true);
$('finish').onclick = finish; $('again').onclick = menu; $('replay').onclick = replay;
$('view').onclick = () => { glasses = !glasses; layout(); };
const setSpeed = (v) => { $('speed').value = v; $('speedOut').textContent = `${String($('speed').value).replace('.', ',')} км/ч`; };
$('speed').oninput = () => setSpeed($('speed').value);
const keys = new Set();
addEventListener('keydown', (ev) => {
  if (screen !== 'run' || ev.target === $('speed')) return;
  if (ON_GLASSES) { if (ev.key === 'Enter') { ev.preventDefault(); finish(); } return; }
  if (ev.key.startsWith('Arrow')) { ev.preventDefault(); keys.add(ev.key); if (ev.key === 'ArrowUp') setSpeed(+$('speed').value + 1); if (ev.key === 'ArrowDown') setSpeed(+$('speed').value - 1); }
});
addEventListener('keyup', (ev) => keys.delete(ev.key)); addEventListener('blur', () => keys.clear());
let drag = null;
$('gl').addEventListener('pointerdown', (ev) => { if (screen === 'run' && !live) { drag = [ev.clientX, ev.clientY, look.ty, look.tp]; $('gl').setPointerCapture(ev.pointerId); } });
$('gl').addEventListener('pointermove', (ev) => { if (!drag) return; const k = 1.3 / innerHeight; look.ty = Math.max(-1.6, Math.min(1.6, drag[2] - (ev.clientX - drag[0]) * k)); look.tp = Math.max(-0.7, Math.min(0.7, drag[3] + (ev.clientY - drag[1]) * k)); });
for (const t of ['pointerup', 'pointercancel']) $('gl').addEventListener(t, () => { drag = null; });
document.addEventListener('visibilitychange', async () => {
  if (document.hidden) return; ctx?.resume();
  if (live && screen === 'run') wake = await navigator.wakeLock?.request('screen').catch(() => null);
});

/* ---------- Цикл ---------- */
const gaze = { yaw: 0, pitch: 0 };
let last = performance.now(), simV = 2.6;
function frame(now) {
  requestAnimationFrame(frame);
  const dt = Math.min(0.1, (now - last) / 1000); last = now;
  if (screen === 'end') return;
  let speed, cadence;
  if (live) { cadence = steps.cadence(now); speed = model.speed(cadence, now); livePose(dt, speed); if (!cadence && speed) cadence = simCadence(speed); }
  else {
    const want = screen === 'run' ? $('speed').value / 3.6 : 2.2;
    simV += (want - simV) * (1 - Math.exp(-dt * 2.2)); if (want === 0 && simV < 0.05) simV = 0;
    speed = simV; cadence = simCadence(speed);
    if (keys.has('ArrowLeft')) look.ty -= dt * 1.5; if (keys.has('ArrowRight')) look.ty += dt * 1.5;
    if (screen === 'run' && !drag && !keys.has('ArrowLeft') && !keys.has('ArrowRight')) { const k = Math.exp(-dt * 1.6); look.ty *= k; look.tp = -0.04 + (look.tp + 0.04) * k; }
    if (screen === 'menu') { look.ty = 0; look.tp = ON_GLASSES ? 0 : -0.16; }
    look.yaw += (look.ty - look.yaw) * Math.min(1, dt * 12); look.pitch += (look.tp - look.pitch) * Math.min(1, dt * 12);
    quat.setFromEuler(e.set(look.pitch, -look.yaw, 0, 'YXZ'));
  }
  fwd.set(0, 0, -1).applyQuaternion(quat); gaze.yaw = Math.atan2(fwd.x, -fwd.z); gaze.pitch = Math.asin(Math.max(-1, Math.min(1, fwd.y)));
  const events = game.update(dt, speed, gaze);
  if (screen === 'run') {
    events.forEach(handle);
    music.setCadence(cadence); music.setEffort(speed < 0.3 ? 0 : 0.35 + 0.65 * pct(speed, 2.6));
    music.drain().forEach((h) => world.hit(h.l));
    if (cadence) { cadSum += cadence * dt; cadT += dt; }
    if ((sampleT -= dt) <= 0) { sampleT = 0.5; samples.push([+speed.toFixed(2), 0, game.layers.reduce((m, l, i) => (l.open ? i : m), -1)]); }
    hud(dt, speed, cadence);
  } else if (Math.random() < dt * 5) world.hit(Math.floor(Math.random() * 3));
  world.update(game, dt, { quat, cadence, time: now / 1000 }); world.render();
}
if (ON_GLASSES) { $('startPhone').hidden = true; $('startSim').textContent = 'Старт'; $('startSim').focus(); }
menu(); requestAnimationFrame(frame);
document.fonts?.ready.then(() => { if (screen === 'menu') menu(); });
window.__trek = { get game() { return game; }, get music() { return music; }, get ctx() { return ctx; }, world, gaze };
