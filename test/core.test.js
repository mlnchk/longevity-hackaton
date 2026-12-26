import test from 'node:test';
import assert from 'node:assert/strict';
import { StepDetector, SpeedModel, stepLength } from '../app/js/motion.js';
import { Game } from '../app/js/game.js';

// Синтетический бег: удар стопы + вторая гармоника + шум, 60 Гц.
function feed(det, cadence, seconds, t0 = 0, amp = 9) {
  let seed = 7; const noise = () => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * 2;
  const f = cadence / 60;
  for (let i = 0; i < seconds * 60; i++) {
    const t = i / 60, ph = 2 * Math.PI * f * t;
    const a = 9.81 + amp * Math.sin(ph) + amp * 0.35 * Math.sin(2 * ph + 0.6) + noise();
    det.push(a * 0.3, a * 0.9, a * 0.316, t0 + t * 1000);
  }
  return t0 + seconds * 1000;
}

for (const [cadence, amp] of [[110, 3], [150, 7], [168, 9], [185, 12]])
  test(`каденс ${cadence}`, () => {
    const d = new StepDetector(), t = feed(d, cadence, 20, 0, amp);
    assert.ok(Math.abs(d.cadence(t) - cadence) < 5, `получили ${d.cadence(t)}`);
    assert.ok(Math.abs(d.steps - cadence / 3) < 4, `шагов ${d.steps}`);
  });

test('стоя шагов нет, после остановки каденс падает в 0', () => {
  const d = new StepDetector();
  let t = feed(d, 100, 20, 0, 0.1);
  assert.equal(d.steps, 0);
  t = feed(d, 165, 10, t);
  assert.ok(d.cadence(t) > 0);
  assert.equal(d.cadence(t + 1600), 0);
});

test('GPS калибрует длину шага, а остановка видна сразу', () => {
  const m = new SpeedModel(), base = 165 / 60 * stepLength(165), real = base * 1.2;
  for (let i = 0; i < 60; i++) { m.speed(165, i * 1000); m.onGps({ lat: 0, lon: 0, accuracy: 5, speed: real }, i * 1000); }
  assert.ok(Math.abs(m.speed(165, 60000) - real) < 0.05);
  assert.equal(m.speed(0, 61000), 0);
});

test('неточный GPS игнорируется', () => {
  const m = new SpeedModel(); m.onGps({ lat: 0, lon: 0, accuracy: 80, speed: 5 }, 0);
  assert.equal(m.speed(0, 100), 0);
});

const run = (g, seconds, speed, gaze = { yaw: 0, pitch: 0 }) => {
  const ev = [];
  for (let i = 0; i < seconds * 30; i++) ev.push(...g.update(1 / 30, typeof speed === 'function' ? speed(g) : speed, typeof gaze === 'function' ? gaze(g) : gaze));
  return ev;
};

test('демо: все пять слоёв открываются за 2 минуты лёгкого бега', () => {
  for (let seed = 1; seed <= 30; seed++) {
    const g = new Game({ seed, preset: 'demo', curved: true });
    run(g, 120, 2.8);
    assert.ok(g.layers.every((l) => l.open), `seed ${seed}: ${g.layers.map((l) => +l.open)}`);
  }
});

test('пробежка: слои открываются постепенно, последний между 5 и 25 минутами', () => {
  const g = new Game({ seed: 3, preset: 'run' });
  let last = 0;
  for (let i = 0; i < 1800 * 10; i++) for (const e of g.update(0.1, 2.8, { yaw: 0, pitch: 0 })) if (e.type === 'layer') last = g.time;
  assert.ok(last > 300 && last < 1500, `последний слой на ${last | 0} с`);
});

test('стоя ничего не собирается', () => {
  const g = new Game({ seed: 2 }); run(g, 60, 0);
  assert.equal(g.caught, 0); assert.equal(g.s, 0);
});

test('дикую ноту ловит только взгляд', () => {
  for (const curved of [false, true]) {
    const a = new Game({ seed: 5, curved: false }); run(a, 60, 2.8);
    assert.equal(a.wild, 0);
    const b = new Game({ seed: 5, curved });
    run(b, 60, 2.8, (g) => ({ yaw: g.beacon()?.yaw ?? 0, pitch: 0.05 }));
    assert.ok(b.wild >= 2, `поймано ${b.wild}`);
  }
});

test('спринт: ускорился - дроп, не ускорился - без штрафа', () => {
  const a = new Game({ seed: 4 }), ea = run(a, 60, (g) => (g.sprint ? 3.6 : 2.8));
  assert.ok(ea.some((e) => e.type === 'drop'));
  const b = new Game({ seed: 4 }), eb = run(b, 60, 2.8);
  assert.ok(!eb.some((e) => e.type === 'drop') && eb.some((e) => e.type === 'sprintEnd'));
  assert.ok(b.score > 0);
});
