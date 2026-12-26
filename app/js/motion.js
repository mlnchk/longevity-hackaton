// Движение: шаги из акселерометра + GPS -> каденс и скорость. Без DOM, тестируется в node.

const clamp = (v, a, b) => Math.min(b, Math.max(a, v));

/** Ищет удары стопы в модуле ускорения. Работает при любом положении телефона. */
export class StepDetector {
  constructor() {
    this.mean = 9.81; this.smooth = 0; this.variance = 1;
    this.last = null; this.lastStep = -1e9; this.armed = true;
    this.intervals = []; this.steps = 0;
  }
  /** Ускорение с гравитацией в м/с², время в мс. Возвращает true, если это шаг. */
  push(x, y, z, t) {
    const mag = Math.hypot(x, y, z);
    if (this.last === null) { this.last = this.first = t; this.mean = mag; return false; }
    const dt = clamp((t - this.last) / 1000, 0.001, 0.1);
    this.last = t;
    this.mean += (mag - this.mean) * (1 - Math.exp(-dt / 1));
    const hp = mag - this.mean;
    this.smooth += (hp - this.smooth) * (1 - Math.exp(-dt / 0.04));
    this.variance += (this.smooth ** 2 - this.variance) * (1 - Math.exp(-dt / 1.5));
    const threshold = Math.max(0.9, 0.6 * Math.sqrt(this.variance));
    if (this.smooth < 0) this.armed = true;
    if (t - this.first < 700 || !this.armed || this.smooth < threshold || t - this.lastStep < 250) return false;
    this.armed = false;
    const gap = t - this.lastStep;
    if (gap < 1200) { this.intervals.push(gap); if (this.intervals.length > 8) this.intervals.shift(); }
    else this.intervals = [];
    this.lastStep = t; this.steps++;
    return true;
  }
  /** Шагов в минуту; 0, если человек остановился. */
  cadence(t) {
    if (t - this.lastStep > 1500 || this.intervals.length < 3) return 0;
    const s = [...this.intervals].sort((a, b) => a - b), m = s.length >> 1;
    return 60000 / (s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2);
  }
}

/** Длина шага в метрах по каденсу: 110 -> 0.70, 165 -> 1.00. */
export const stepLength = (cadence) => clamp(0.7 + (cadence - 110) * 0.0055, 0.55, 1.25);

export function haversine(a, b) {
  const r = Math.PI / 180, dLat = (b.lat - a.lat) * r, dLon = (b.lon - a.lon) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * r) * Math.cos(b.lat * r) * Math.sin(dLon / 2) ** 2;
  return 12742000 * Math.asin(Math.sqrt(h));
}

/**
 * Шаги реагируют сразу, но не знают длину шага. GPS знает скорость, но опаздывает на секунды.
 * Поэтому скорость берём от шагов, а GPS только калибрует длину шага.
 */
export class SpeedModel {
  constructor() { this.k = 1; this.gps = null; this.fix = null; this.sawSteps = false; }
  onGps({ lat, lon, accuracy, speed }, t) {
    if (accuracy > 25) return;
    let v = speed;
    if (v == null || Number.isNaN(v)) {
      if (!this.fix) { this.fix = { lat, lon, t }; return; }
      const dt = (t - this.fix.t) / 1000;
      if (dt < 4) return;
      v = haversine(this.fix, { lat, lon }) / dt;
      this.fix = { lat, lon, t };
    }
    if (v < 0 || v > 9) return;
    this.gps = { v, t };
    if (v > 1 && this.lastCadence > 80) {
      const ratio = v / (this.lastCadence / 60 * stepLength(this.lastCadence));
      this.k = clamp(this.k + 0.12 * (ratio - this.k), 0.6, 1.6);
    }
  }
  speed(cadence, t) {
    this.lastCadence = cadence;
    if (cadence > 0) { this.sawSteps = true; return cadence / 60 * stepLength(cadence) * this.k; }
    if (this.sawSteps) return 0;
    return this.gps && t - this.gps.t < 5000 && this.gps.v > 0.6 ? this.gps.v : 0;
  }
}

/** Каденс для симулятора: 1.3 м/с -> ~109, 2.8 м/с -> ~166. */
export const simCadence = (v) => (v < 0.3 ? 0 : clamp(60 + v * 38, 80, 186));
