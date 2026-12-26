// Правила игры. Без DOM и three.js, тестируется в node.

export const LAYERS = [
  { name: 'Барабаны', color: '#ff5a3c' },
  { name: 'Бас', color: '#ffb52e' },
  { name: 'Аккорды', color: '#5fe3a1' },
  { name: 'Арпеджио', color: '#54c7ff' },
  { name: 'Мелодия', color: '#ff8fd0' },
];
export const LANE = [-1.3, -0.65, 0, 0.65, 1.3];
export const EYE = 1.6;

// demo: весь трек открывается примерно за полторы минуты. run: рассчитан на обычную пробежку.
export const PRESETS = {
  demo: { need: 5, mix: 0, gateFirst: 90, gateEvery: 190, sprint: 16, hold: 7, wildEvery: 48 },
  run: { need: 60, mix: 0.35, gateFirst: 500, gateEvery: 600, sprint: 30, hold: 18, wildEvery: 90 },
};

export function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const VIEW = 75;            // на сколько метров вперёд расставляем ноты
const GAZE = 8 * Math.PI / 180;
const LOCK_TIME = 0.45;

export class Game {
  /** curved: дорожка симулятора изгибается; в реальном мире маршрут неизвестен, линия прямая. */
  constructor({ seed = 1, preset = 'demo', curved = false } = {}) {
    this.rules = PRESETS[preset];
    this.rand = rng(seed);
    this.curved = curved;
    this.s = 0; this.time = 0; this.moving = 0;
    this.notes = []; this.id = 0;
    this.layers = LAYERS.map(() => ({ count: 0, open: false }));
    this.planned = LAYERS.map(() => 0);
    this.score = 0; this.caught = 0; this.wild = 0; this.drops = 0; this.section = 0; this.extra = 0;
    this.avg = null; this.sprint = null; this.boost = 0;
    this.nextS = 10; this.nextWild = 30; this.gate = this.rules.gateFirst;
    this.spawn();
  }

  /** Осевая линия дорожки. */
  center(s) { return this.curved ? 9 * Math.sin(s / 48) + 4 * Math.sin(s / 21 + 1) : 0; }
  slope(s) { return this.curved ? 9 / 48 * Math.cos(s / 48) + 4 / 21 * Math.cos(s / 21 + 1) : 0; }
  /** Точка на d метров впереди со сдвигом x -> сдвиг вправо относительно бегуна. */
  localX(d, x) { return this.center(this.s + d) - this.center(this.s) - this.slope(this.s) * d + x; }

  spawn() {
    while (this.nextS < this.s + VIEW) {
      // Инструменты идут по порядку: барабаны, бас, аккорды... Считаем уже расставленные ноты, а не собранные.
      const next = this.layers.findIndex((l, i) => !l.open && this.planned[i] < this.rules.need);
      const layer = next >= 0 && this.rand() >= this.rules.mix ? next : Math.floor(this.rand() * 5);
      const n = 3 + Math.floor(this.rand() * 3), up = this.rand() < 0.5 ? 1 : -1;
      for (let i = 0; i < n; i++) {
        this.notes.push({ id: this.id++, s: this.nextS, x: LANE[layer], y: 1.35 + up * (i - n / 2) * 0.1, layer, wild: false, lock: 0 });
        this.planned[layer]++; this.nextS += 4.5;
      }
      this.nextS += 3 + this.rand() * 4;
    }
    while (this.nextWild < this.s + VIEW) {
      this.notes.push({ id: this.id++, s: this.nextWild, x: this.rand() < 0.5 ? -6 : 6, y: 2.1, layer: 4, wild: true, lock: 0 });
      this.nextWild += this.rules.wildEvery * (0.8 + this.rand() * 0.4);
    }
  }

  openNext(events) {
    const i = this.layers.findIndex((l) => !l.open);
    if (i < 0) return false;
    this.layers[i].open = true; this.layers[i].count = this.rules.need;
    events.push({ type: 'layer', layer: i });
    return true;
  }

  catch(note, events) {
    note.gone = true;
    const value = (note.wild ? 5 : 1) * (this.boost > 0 ? 2 : 1);
    this.score += value; this.caught++;
    if (note.wild) this.wild++;
    events.push({ type: 'catch', note, value });
    const locked = this.layers.findIndex((l) => !l.open);
    // Нота чужого цвета тоже идёт в копилку закрытого слоя: ничего не теряется.
    if (locked >= 0) {
      const target = this.layers[note.layer].open || note.wild ? locked : note.layer;
      const l = this.layers[target];
      l.count = Math.min(this.rules.need, l.count + (note.wild ? 3 : 1));
      if (l.count >= this.rules.need && !l.open) { l.open = true; events.push({ type: 'layer', layer: target }); }
    } else if (++this.extra >= this.rules.need * 3) {
      this.extra = 0; this.section++;
      events.push({ type: 'section', section: this.section });
    }
  }

  /** gaze: { yaw, pitch } в радианах, вправо и вверх положительно. */
  update(dt, speed, gaze) {
    const events = [];
    this.time += dt;
    this.s += speed * dt;
    if (speed > 0.5) {
      this.moving += dt;
      this.avg = this.avg === null ? speed : this.avg + (speed - this.avg) * (1 - Math.exp(-dt / 40));
    }
    this.boost = Math.max(0, this.boost - dt);
    this.spawn();

    for (const n of this.notes) {
      const d = n.s - this.s;
      if (n.wild) {
        const yaw = Math.atan2(this.localX(d, n.x), Math.max(d, 0.01)), pitch = Math.atan2(n.y - EYE, Math.max(d, 0.01));
        const on = d > 1.5 && d < 22 && Math.hypot(yaw - gaze.yaw, pitch - gaze.pitch) < GAZE;
        n.lock = on ? n.lock + dt / LOCK_TIME : Math.max(0, n.lock - dt * 2);
        if (n.lock >= 1) this.catch(n, events);
        else if (d < 0) { n.gone = true; events.push({ type: 'miss', note: n }); }
      } else if (d < 0.9) this.catch(n, events);
    }
    this.notes = this.notes.filter((n) => !n.gone);

    if (!this.sprint && this.s >= this.gate) {
      const base = this.avg ?? speed;
      this.sprint = { t: 0, held: 0, target: Math.max(base * 1.15, base + 0.3), dur: this.rules.sprint, need: this.rules.hold };
      this.gate = Infinity;
      events.push({ type: 'sprint' });
    }
    if (this.sprint) {
      const sp = this.sprint;
      sp.t += dt;
      if (speed >= sp.target) sp.held += dt;
      if (sp.held >= sp.need) {
        this.sprint = null; this.drops++; this.boost = 16; this.score += 10;
        this.gate = this.s + this.rules.gateEvery;
        events.push({ type: 'drop' });
        this.openNext(events);
      } else if (sp.t >= sp.dur) {
        this.sprint = null; this.gate = this.s + this.rules.gateEvery;
        events.push({ type: 'sprintEnd' });
      }
    }
    return events;
  }

  /** Ближайшая дикая нота, на которую уже можно посмотреть. */
  beacon() {
    let best = null;
    for (const n of this.notes) {
      const d = n.s - this.s;
      if (n.wild && d < 22 && d > 1.5 && (!best || d < best.d)) best = { note: n, d, yaw: Math.atan2(this.localX(d, n.x), d) };
    }
    return best;
  }
}
