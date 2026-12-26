// Синтезированный трек из пяти слоёв. Ни одного аудиофайла: всё строится из seed.
import { rng } from './game.js';

const MINOR = [0, 2, 3, 5, 7, 8, 10];
const PROGS = [[0, 5, 2, 6], [0, 3, 5, 4], [5, 6, 0, 2], [0, 2, 5, 3], [0, 6, 5, 6], [3, 5, 0, 6]];
const KEYS = ['До', 'До-диез', 'Ре', 'Ми-бемоль', 'Ми', 'Фа', 'Фа-диез', 'Соль', 'Ля-бемоль', 'Ля', 'Си-бемоль', 'Си'];
const LEVEL = [0.85, 0.5, 0.3, 0.26, 0.3];

export const keyName = (seed) => `${KEYS[Math.floor(rng(seed)() * 12)]} минор`;

export class Music {
  constructor(ctx, seed, layers = []) {
    this.ctx = ctx;
    const r = rng(seed);
    this.root = 32.703 * 2 ** (Math.floor(r() * 12) / 12);
    const a = Math.floor(r() * PROGS.length);
    this.progs = [PROGS[a], PROGS[(a + 1 + Math.floor(r() * (PROGS.length - 1))) % PROGS.length]];
    this.arp = Array.from({ length: 8 }, () => Math.floor(r() * 5));
    this.arpOn = Array.from({ length: 16 }, (_, i) => i % 2 === 0 || r() < 0.45);
    this.lead = [0, 1].map(() => Array.from({ length: 32 }, (_, i) => (i % 2 ? null : r() < (i % 8 === 0 ? 0.95 : 0.42) ? Math.floor(r() * 6) : null)));
    this.bassOn = Array.from({ length: 16 }, (_, i) => i === 0 || i === 10 || (i % 2 === 0 && r() < 0.35));
    this.ghost = [7, 9, 14, 15].filter(() => r() < 0.5);
    this.section = 0; this.bpm = 120; this.targetBpm = 120; this.step = 0; this.hits = []; this.combo = 0;

    const g = (v, to) => { const n = ctx.createGain(); n.gain.value = v; n.connect(to); return n; };
    const comp = ctx.createDynamicsCompressor();
    comp.threshold.value = -14; comp.ratio.value = 4; comp.attack.value = 0.004; comp.release.value = 0.18;
    this.out = g(0.6, ctx.destination); comp.connect(this.out);
    this.high = ctx.createBiquadFilter(); this.high.type = 'highpass'; this.high.frequency.value = 20; this.high.connect(comp);
    this.low = ctx.createBiquadFilter(); this.low.type = 'lowpass'; this.low.frequency.value = 500; this.low.Q.value = 0.8; this.low.connect(this.high);
    this.duck = g(1, this.low);
    this.fx = g(0.5, comp);
    const verb = ctx.createConvolver(), len = ctx.sampleRate * 2, ir = ctx.createBuffer(2, len, ctx.sampleRate);
    for (let c = 0; c < 2; c++) { const d = ir.getChannelData(c); for (let i = 0; i < len; i++) d[i] = (Math.random() * 2 - 1) * (1 - i / len) ** 3.2; }
    verb.buffer = ir; verb.connect(g(0.35, this.low)); this.verb = g(1, verb);
    const delay = this.delay = ctx.createDelay(1.5); delay.delayTime.value = 0.27;
    const fb = g(0.38, delay); delay.connect(fb); delay.connect(g(0.5, this.duck));
    this.bus = LEVEL.map((_, i) => g(0, i === 0 ? this.low : this.duck));
    this.bus[2].connect(this.verb); this.bus[4].connect(this.verb); this.bus[3].connect(delay); this.bus[4].connect(delay);
    this.fx.connect(this.verb);
    this.padBus = g(0.13, this.duck); this.padBus.connect(this.verb);

    const nlen = ctx.sampleRate; this.noise = ctx.createBuffer(1, nlen, ctx.sampleRate);
    const nd = this.noise.getChannelData(0); for (let i = 0; i < nlen; i++) nd[i] = Math.random() * 2 - 1;
    // Нарастающий шум во время спринта.
    this.riser = g(0, comp); this.riserF = ctx.createBiquadFilter(); this.riserF.type = 'bandpass'; this.riserF.Q.value = 1.5; this.riserF.frequency.value = 400; this.riserF.connect(this.riser);
    this.riserSrc = ctx.createBufferSource(); this.riserSrc.buffer = this.noise; this.riserSrc.loop = true; this.riserSrc.connect(this.riserF); this.riserSrc.start();

    this.open = LEVEL.map(() => false);
    layers.forEach((i) => this.unlock(i, true));
    this.next = ctx.currentTime + 0.1;
    this.timer = setInterval(() => this.tick(), 25);
  }

  hz(deg, oct) { const o = Math.floor(deg / 7); return this.root * 2 ** ((MINOR[deg - o * 7] + 12 * (o + oct)) / 12); }
  chord(bar = Math.floor(this.step / 16)) { return this.progs[this.section % 2][bar % 4]; }

  unlock(i, quiet) {
    this.open[i] = true;
    this.bus[i].gain.setTargetAtTime(LEVEL[i], this.ctx.currentTime, 0.15);
    if (!quiet) [0, 2, 4, 7].forEach((d, k) => this.pluck(this.hz(this.chord() + d, 4), this.ctx.currentTime + k * 0.06, 0.5, this.fx, 'triangle', 0.22));
  }
  /** Темп равен каденсу: один шаг - одна доля. */
  setCadence(c) { if (c > 0) this.targetBpm = Math.min(190, Math.max(90, c)); }
  /** 0 - стоишь, трек глухой, как из-за стены. 1 - бежишь, звук полностью открыт. */
  setEffort(e) {
    const t = this.ctx.currentTime;
    this.low.frequency.setTargetAtTime(280 * 60 ** Math.min(1, Math.max(0, e)), t, 0.35);
    this.bus[0].gain.setTargetAtTime(this.open[0] && e > 0.04 ? LEVEL[0] : 0, t, 0.25);
  }
  setTension(p) {
    const t = this.ctx.currentTime;
    this.high.frequency.setTargetAtTime(20 + p * 420, t, 0.15);
    this.riser.gain.setTargetAtTime(p * 0.16, t, 0.15);
    this.riserF.frequency.setTargetAtTime(400 + p * 5000, t, 0.15);
  }
  drop() {
    this.setTension(0);
    const t = this.ctx.currentTime;
    this.kick(t, 1.5); this.burst(t, 1.8, 0.5, 5000, this.fx);
    this.step = 0; this.next = Math.max(this.next, t + 0.02);
  }
  catchNote(pan, wild) {
    this.combo++;
    const t = this.ctx.currentTime, p = this.ctx.createStereoPanner(); p.pan.value = pan; p.connect(this.fx);
    const deg = this.chord() + [0, 2, 4, 7, 9, 11][this.combo % 6];
    this.pluck(this.hz(deg, 4), t, wild ? 0.9 : 0.35, p, 'triangle', 0.4);
    if (wild) [2, 4, 7].forEach((d, i) => this.pluck(this.hz(deg + d, 4), t + 0.07 * (i + 1), 0.8, p, 'sine', 0.35));
  }
  /** Звуковой маяк: слышно, с какой стороны нота. Работает и на очках без дисплея. */
  ping(pan) {
    const p = this.ctx.createStereoPanner(); p.pan.value = Math.min(1, Math.max(-1, pan)); p.connect(this.fx);
    const t = this.ctx.currentTime; this.pluck(this.hz(7, 5), t, 0.18, p, 'sine', 0.35); this.pluck(this.hz(11, 5), t + 0.09, 0.22, p, 'sine', 0.3);
  }

  tick() {
    const now = this.ctx.currentTime;
    if (this.next < now - 0.3) this.next = now + 0.05; // вкладка спала
    while (this.next < now + 0.13) {
      this.play(this.step, this.next);
      this.bpm += (this.targetBpm - this.bpm) * 0.06;
      this.next += 15 / this.bpm;
      this.step++;
      if (this.step % 16 === 0) this.delay.delayTime.setTargetAtTime(45 / this.bpm, this.next, 0.1);
    }
  }
  play(step, t) {
    const i = step % 16, bar = Math.floor(step / 16), c = this.chord(bar), s16 = 15 / this.bpm;
    const hit = (l) => this.open[l] && this.hits.push({ l, t });
    if (i === 0) this.pad(c, t, s16 * 16.5);
    if (this.open[0]) {
      if (i === 0 || i === 10 || (bar % 4 === 3 && i === 13)) { this.kick(t, 1); hit(0); }
      if (i === 4 || i === 12) { this.snare(t, 0.8); hit(0); }
      if (this.ghost.includes(i)) this.snare(t, 0.16);
      if (i % 2 === 0) this.burst(t, i % 4 === 2 ? 0.07 : 0.035, 0.16, 8000, this.bus[0]);
    }
    if (this.open[1] && this.bassOn[i]) { this.bass(this.hz(c, 1), t, s16 * (i === 0 ? 5 : 2.4)); hit(1); }
    if (this.open[2] && (i === 0 || i === 6 || i === 11)) {
      [0, 2, 4, 6].forEach((d) => this.stab(this.hz(c + d, 3), t, s16 * 4)); hit(2);
    }
    if (this.open[3] && this.arpOn[i]) { this.pluck(this.hz(c + [0, 2, 4, 7, 9][this.arp[i % 8]], 4), t, 0.22, this.bus[3], 'square', 0.35); if (i % 4 === 0) hit(3); }
    const l = this.lead[this.section % 2][step % 32];
    if (this.open[4] && l !== null) { this.sing(this.hz(c + [0, 2, 4, 6, 7, 9][l], 4), t, s16 * 3.4); hit(4); }
  }

  env(peak, t, a, d, to) {
    const g = this.ctx.createGain(); g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(peak, t + a); g.gain.exponentialRampToValueAtTime(0.0001, t + a + d);
    g.connect(to); return g;
  }
  osc(type, f, t, d, to, det = 0) {
    const o = this.ctx.createOscillator(); o.type = type; o.frequency.setValueAtTime(f, t); o.detune.value = det;
    o.connect(to); o.start(t); o.stop(t + d); return o;
  }
  kick(t, v) {
    const o = this.osc('sine', 160, t, 0.4, this.env(v, t, 0.002, 0.32, v > 1 ? this.fx : this.bus[0]));
    o.frequency.exponentialRampToValueAtTime(44, t + 0.11);
    const d = this.duck.gain; d.setTargetAtTime(0.45, t, 0.006); d.setTargetAtTime(1, t + 0.07, 0.07);
  }
  burst(t, d, v, hp, to) {
    const s = this.ctx.createBufferSource(), f = this.ctx.createBiquadFilter();
    s.buffer = this.noise; s.loop = true; f.type = 'highpass'; f.frequency.value = hp;
    s.connect(f); f.connect(this.env(v, t, 0.002, d, to)); s.start(t, Math.random() * 0.5); s.stop(t + d + 0.05);
  }
  snare(t, v) { this.burst(t, 0.14, v * 0.6, 1600, this.bus[0]); this.osc('triangle', 195, t, 0.15, this.env(v * 0.6, t, 0.002, 0.1, this.bus[0])); }
  bass(f, t, d) {
    const flt = this.ctx.createBiquadFilter(); flt.type = 'lowpass'; flt.Q.value = 5;
    flt.frequency.setValueAtTime(700, t); flt.frequency.exponentialRampToValueAtTime(140, t + d);
    const e = this.env(0.6, t, 0.01, d, this.bus[1]); flt.connect(e);
    this.osc('sawtooth', f, t, d + 0.05, flt, -9); this.osc('sawtooth', f, t, d + 0.05, flt, 9); this.osc('sine', f, t, d + 0.05, e);
  }
  stab(f, t, d) {
    const flt = this.ctx.createBiquadFilter(); flt.type = 'lowpass'; flt.frequency.setValueAtTime(2600, t); flt.frequency.exponentialRampToValueAtTime(500, t + d);
    flt.connect(this.env(0.22, t, 0.01, d, this.bus[2]));
    this.osc('sawtooth', f, t, d + 0.05, flt, -8); this.osc('sawtooth', f, t, d + 0.05, flt, 8);
  }
  pad(c, t, d) {
    const g = this.ctx.createGain(); g.gain.setValueAtTime(0, t); g.gain.linearRampToValueAtTime(0.4, t + d * 0.3); g.gain.linearRampToValueAtTime(0, t + d); g.connect(this.padBus);
    [0, 4, 9].forEach((x, i) => this.osc(i ? 'triangle' : 'sawtooth', this.hz(c + x, i ? 3 : 2), t, d, g, i * 5));
  }
  pluck(f, t, d, to, type, v) { this.osc(type, f, t, d + 0.05, this.env(v, t, 0.004, d, to)); }
  sing(f, t, d) {
    const e = this.env(0.35, t, 0.03, d, this.bus[4]), o = this.osc('triangle', f, t, d + 0.1, e);
    this.osc('sine', f * 2, t, d + 0.1, e, 4);
    const l = this.osc('sine', 5.5, t, d + 0.1, this.ctx.createGain()), lg = this.ctx.createGain(); lg.gain.value = f * 0.006; l.disconnect(); l.connect(lg); lg.connect(o.frequency);
  }

  /** Удары, которые уже прозвучали: по ним рисуются волны на линиях. */
  drain() { const now = this.ctx.currentTime, r = this.hits.filter((h) => h.t <= now); this.hits = this.hits.filter((h) => h.t > now); return r; }
  stop() {
    clearInterval(this.timer);
    this.out.gain.setTargetAtTime(0, this.ctx.currentTime, 0.4);
    setTimeout(() => { this.riserSrc.stop(); this.out.disconnect(); }, 2500);
  }
}
