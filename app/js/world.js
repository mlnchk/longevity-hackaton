// Рендер. Две сцены: env (мир симулятора) и ar (то, что рисуют очки или телефон поверх мира).
import * as THREE from '../vendor/three.module.min.js';
import { LAYERS, LANE, EYE, rng } from './game.js';

const COL = LAYERS.map((l) => new THREE.Color(l.color));
const GOLD = new THREE.Color('#fff0a8');
const SEG = 130, FAR = 72, HIST = 150;
const M = new THREE.Matrix4(), Q = new THREE.Quaternion(), V = new THREE.Vector3(), S = new THREE.Vector3(), UP = new THREE.Vector3(0, 1, 0);

function glowTexture() {
  const c = document.createElement('canvas'); c.width = c.height = 128;
  const g = c.getContext('2d'), r = g.createRadialGradient(64, 64, 0, 64, 64, 64);
  r.addColorStop(0, 'rgba(255,255,255,.9)'); r.addColorStop(0.3, 'rgba(255,255,255,.28)'); r.addColorStop(1, 'rgba(255,255,255,0)');
  g.fillStyle = r; g.fillRect(0, 0, 128, 128);
  return new THREE.CanvasTexture(c);
}

export class World {
  constructor(canvas) {
    this.r = new THREE.WebGLRenderer({ canvas, antialias: true, alpha: true, powerPreference: 'high-performance' });
    this.r.autoClear = false; this.r.setPixelRatio(Math.min(devicePixelRatio, 2));
    this.cam = new THREE.PerspectiveCamera(60, 1, 0.1, 600);
    this.envName = 'sim'; this.glasses = false; this.fov = 60;
    this.env = new THREE.Scene(); this.ar = new THREE.Scene();
    this.glow = glowTexture();
    this.pool = new Map(); this.bursts = [];
    this.wave = LAYERS.map(() => new Float32Array(HIST)); this.waveAt = 0; this.pulse = [0, 0, 0, 0, 0]; this.soft = [0, 0, 0, 0, 0]; this.waveT = 0;
    this.lit = [0, 0, 0, 0, 0]; this.bob = 0;
    this.buildEnv(); this.buildAr();
    addEventListener('resize', () => this.resize()); this.resize();
  }
  setMode(env, glasses, fov) { this.envName = env; this.glasses = glasses; this.fov = fov; this.resize(); }
  resize() {
    const w = innerWidth, h = innerHeight;
    this.r.setSize(w, h, false);
    // На узком экране держим горизонтальный угол, иначе боковых нот не видно.
    this.cam.aspect = w / h;
    this.cam.fov = this.envName === 'sim' && w < h ? 72 : this.fov;
    this.cam.updateProjectionMatrix();
    // Окно дисплея очков: 20 градусов по вертикали и горизонтали.
    const side = h * Math.tan(10 * Math.PI / 180) / Math.tan(this.cam.fov * Math.PI / 360);
    this.box = { x: (w - side) / 2, y: (h - side) / 2, side };
  }

  buildEnv() {
    const e = this.env, haze = new THREE.Color('#f2a27c');
    e.fog = new THREE.Fog(haze, 30, 190);
    const sky = new THREE.Mesh(new THREE.SphereGeometry(400, 32, 24), new THREE.ShaderMaterial({
      side: THREE.BackSide, fog: false, depthWrite: false,
      vertexShader: 'varying vec3 p;void main(){p=normalize(position);gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}',
      fragmentShader: `varying vec3 p;void main(){float h=max(p.y,0.);
        vec3 c=mix(vec3(.95,.55,.40),vec3(.86,.42,.47),smoothstep(0.,.13,h));
        c=mix(c,vec3(.30,.27,.50),smoothstep(.1,.38,h));c=mix(c,vec3(.10,.13,.32),smoothstep(.35,.9,h));
        float s=dot(p,normalize(vec3(-.22,.055,-1.)));
        c+=vec3(1.,.62,.3)*pow(max(s,0.),60.)*.55;c=mix(c,vec3(1.,.93,.72),smoothstep(.9988,.9991,s));
        gl_FragColor=vec4(c,1.);}`,
    }));
    this.sky = sky; e.add(sky);
    e.add(new THREE.HemisphereLight('#ffc9ae', '#26304a', 1.5));
    const sun = new THREE.DirectionalLight('#ffb27a', 2.2); sun.position.set(-20, 12, -60); e.add(sun);
    const ground = new THREE.Mesh(new THREE.CircleGeometry(300, 48), new THREE.MeshLambertMaterial({ color: '#33503f' }));
    ground.rotation.x = -Math.PI / 2; ground.position.y = -0.04; e.add(ground);
    this.path = this.strip(3.1, new THREE.MeshLambertMaterial({ color: '#8b7f86' }), 130); e.add(this.path.mesh);
    this.dash = Array.from({ length: 2 }, (_, i) => { const s = this.strip(0.07, new THREE.MeshLambertMaterial({ color: '#e9d8cb' }), 130); s.x = i ? 2.85 : -2.85; e.add(s.mesh); return s; });

    const r = rng(11);
    // Дальние холмы.
    for (let i = 0; i < 26; i++) {
      const a = i / 26 * Math.PI * 2, m = new THREE.Mesh(new THREE.SphereGeometry(1, 14, 8), new THREE.MeshBasicMaterial({ color: new THREE.Color('#5b4668').lerp(haze, 0.25 + r() * 0.3), fog: false }));
      m.position.set(Math.sin(a) * 260, -8, Math.cos(a) * 260); m.scale.set(50 + r() * 30, 18 + r() * 24, 40); e.add(m);
    }
    const N = this.trees = Array.from({ length: 150 }, (_, i) => ({ s: i * 1.35 + r(), x: (r() < 0.5 ? -1 : 1) * (6.5 + r() ** 1.6 * 38), h: 0.75 + r() * 0.8, t: r() < 0.45 ? 1 : 0, rot: r() * 6, sh: r() }));
    this.LOOP = 150 * 1.35;
    const inst = (geo, color, n) => { const m = new THREE.InstancedMesh(geo, new THREE.MeshLambertMaterial({ color, flatShading: true }), n); m.frustumCulled = false; e.add(m); return m; };
    this.trunk = inst(new THREE.CylinderGeometry(0.1, 0.17, 2.6, 6), '#4a3540', N.length);
    this.crown = inst(new THREE.IcosahedronGeometry(1.5, 1), '#ffffff', N.length);
    this.crown2 = inst(new THREE.IcosahedronGeometry(1.05, 1), '#ffffff', N.length);
    const cc = new THREE.Color();
    N.forEach((t, i) => { cc.set(t.t ? '#c9603f' : '#4c7a55').offsetHSL((t.sh - 0.5) * 0.04, 0, (t.sh - 0.5) * 0.12); this.crown.setColorAt(i, cc); this.crown2.setColorAt(i, cc.offsetHSL(0.01, 0, 0.05)); });
    this.lampPole = inst(new THREE.CylinderGeometry(0.05, 0.07, 4.2, 6), '#2b2a3c', 14);
    this.lampHead = new THREE.InstancedMesh(new THREE.SphereGeometry(0.2, 12, 10), new THREE.MeshBasicMaterial({ color: '#fff1c9' }), 14); this.lampHead.frustumCulled = false; e.add(this.lampHead);
  }

  strip(width, mat, far) {
    const n = 60, g = new THREE.BufferGeometry(), pos = new Float32Array((n + 1) * 6), nor = new Float32Array((n + 1) * 6), idx = [];
    for (let i = 0; i <= n; i++) nor[i * 6 + 1] = nor[i * 6 + 4] = 1;
    for (let i = 0; i < n; i++) { const a = i * 2; idx.push(a, a + 1, a + 2, a + 1, a + 3, a + 2); }
    g.setAttribute('position', new THREE.BufferAttribute(pos, 3)); g.setAttribute('normal', new THREE.BufferAttribute(nor, 3)); g.setIndex(idx);
    const mesh = new THREE.Mesh(g, mat); mesh.frustumCulled = false; mat.side = THREE.DoubleSide;
    return { mesh, pos, n, far, w: width, x: 0 };
  }
  layStrip(st, game, y) {
    for (let i = 0; i <= st.n; i++) {
      const d = -6 + (i / st.n) ** 1.6 * (st.far + 6), x = game.localX(d, st.x);
      st.pos.set([x - st.w, y, -d, x + st.w, y, -d], i * 6);
    }
    st.mesh.geometry.attributes.position.needsUpdate = true;
  }

  buildAr() {
    const a = this.ar;
    a.add(new THREE.HemisphereLight('#ffffff', '#8888aa', 2.2));
    const l = new THREE.DirectionalLight('#ffffff', 2); l.position.set(-3, 6, 4); a.add(l);
    // Нотный стан: пять линий, по одной на инструмент.
    this.staff = LAYERS.map((_, i) => {
      const g = new THREE.BufferGeometry(), pos = new Float32Array((SEG + 1) * 6), col = new Float32Array((SEG + 1) * 8), idx = [];
      for (let k = 0; k < SEG; k++) { const b = k * 2; idx.push(b, b + 1, b + 2, b + 1, b + 3, b + 2); }
      g.setAttribute('position', new THREE.BufferAttribute(pos, 3)); g.setAttribute('color', new THREE.BufferAttribute(col, 4)); g.setIndex(idx);
      const m = new THREE.Mesh(g, new THREE.MeshBasicMaterial({ vertexColors: true, transparent: true, side: THREE.DoubleSide, depthWrite: false }));
      m.frustumCulled = false; a.add(m); return { m, pos, col, i };
    });
    this.headGeo = new THREE.SphereGeometry(0.2, 20, 14); this.headGeo.scale(1.25, 0.88, 0.95); this.headGeo.rotateZ(0.4);
    this.stemGeo = new THREE.CylinderGeometry(0.028, 0.028, 0.78, 6); this.stemGeo.translate(0.21, 0.42, 0);
    const f = new THREE.Shape(); f.moveTo(0.2, 0.82); f.bezierCurveTo(0.24, 0.62, 0.5, 0.6, 0.42, 0.28); f.bezierCurveTo(0.42, 0.45, 0.3, 0.5, 0.2, 0.52);
    this.flagGeo = new THREE.ShapeGeometry(f, 10);
    this.ringGeo = new THREE.RingGeometry(0.62, 0.7, 48); this.ballGeo = new THREE.SphereGeometry(0.032, 10, 8);
    this.gate = new THREE.Group();
    COL.forEach((c, i) => { const m = new THREE.Mesh(new THREE.TorusGeometry(2.1 + i * 0.13, 0.035, 8, 48, Math.PI), new THREE.MeshBasicMaterial({ color: c })); this.gate.add(m); });
    this.gate.visible = false; a.add(this.gate);
  }
  makeNote(n) {
    const g = new THREE.Group(), c = n.wild ? GOLD : COL[n.layer];
    const mat = new THREE.MeshLambertMaterial({ color: c, emissive: c, emissiveIntensity: 0.45, side: THREE.DoubleSide });
    const body = new THREE.Group(); body.add(new THREE.Mesh(this.headGeo, mat), new THREE.Mesh(this.stemGeo, mat), new THREE.Mesh(this.flagGeo, mat));
    if (n.wild) { const b = body.clone(); b.position.x = 0.5; b.rotation.z = -0.1; body.add(b); body.scale.setScalar(1.5); }
    const halo = new THREE.Sprite(new THREE.SpriteMaterial({ map: this.glow, color: c, transparent: true, blending: THREE.AdditiveBlending, depthWrite: false, opacity: 0.7 }));
    halo.scale.setScalar(n.wild ? 3 : 1.5); g.add(halo, body); g.userData = { body, halo, mat };
    if (n.wild) { const ring = new THREE.Mesh(this.ringGeo, new THREE.MeshBasicMaterial({ color: '#ffffff', transparent: true, side: THREE.DoubleSide })); ring.scale.setScalar(2); g.add(ring); g.userData.ring = ring; }
    this.ar.add(g); return g;
  }
  dropNote(g) { this.ar.remove(g); g.traverse((o) => o.material?.dispose()); }

  hit(layer) { this.pulse[layer] = 1; }
  burst(x, y, d, layer, big) {
    const c = big ? GOLD : COL[layer], n = big ? 26 : 10, mat = new THREE.MeshBasicMaterial({ color: c, transparent: true });
    const parts = Array.from({ length: n }, () => { const m = new THREE.Mesh(this.ballGeo, mat); m.position.set(x, y, -Math.max(d, 2.6)); m.userData.v = new THREE.Vector3((Math.random() - 0.5) * 5, Math.random() * 3.5, -2 - Math.random() * 3); this.ar.add(m); return m; });
    this.bursts.push({ parts, mat, t: 0 });
  }

  update(game, dt, { quat, cadence = 0, time }) {
    const sim = this.envName === 'sim';
    if (game !== this.game) { // номера нот в новой игре начинаются с нуля
      for (const g of this.pool.values()) this.dropNote(g);
      this.pool.clear(); this.game = game;
    }
    if (sim && cadence) this.bob += dt * cadence / 60 * Math.PI;
    this.cam.position.set(sim ? Math.sin(this.bob) * 0.025 : 0, EYE + (sim && cadence ? Math.abs(Math.sin(this.bob)) * 0.05 : 0), 0);
    this.cam.quaternion.copy(quat);

    if (sim) {
      this.layStrip(this.path, game, 0); this.dash.forEach((d) => this.layStrip(d, game, 0.012));
      this.sky.rotation.y = -Math.atan(game.slope(game.s)) * -1;
      const wrap = (s) => { const L = this.LOOP; return ((s - game.s) % L + L) % L - 12; };
      this.trees.forEach((t, i) => {
        const d = wrap(t.s), x = game.localX(d, t.x), h = t.h, y = 2.2 * h;
        Q.setFromAxisAngle(UP, t.rot);
        this.trunk.setMatrixAt(i, M.compose(V.set(x, 1.2 * h, -d), Q, S.setScalar(h)));
        this.crown.setMatrixAt(i, M.compose(V.set(x, y + 1.2 * h, -d), Q, S.set(h, h * (t.t ? 1.05 : 1.45), h)));
        this.crown2.setMatrixAt(i, M.compose(V.set(x + 0.7 * h, y + 2.1 * h, -d + 0.3), Q, S.setScalar(h)));
      });
      for (let i = 0; i < 14; i++) {
        const d = wrap(i * this.LOOP / 14), x = game.localX(d, i % 2 ? 4 : -4); Q.identity();
        this.lampPole.setMatrixAt(i, M.compose(V.set(x, 2.1, -d), Q, S.setScalar(1)));
        this.lampHead.setMatrixAt(i, M.compose(V.set(x, 4.3, -d), Q, S.setScalar(1)));
      }
      for (const m of [this.trunk, this.crown, this.crown2, this.lampPole, this.lampHead]) m.instanceMatrix.needsUpdate = true;
    }

    // Волны бегут от бегуна вперёд по линиям открытых инструментов.
    this.waveT += dt;
    while (this.waveT > 1 / 60) {
      this.waveT -= 1 / 60; this.waveAt = (this.waveAt + 1) % HIST;
      this.pulse = this.pulse.map((p, i) => { this.soft[i] += (p - this.soft[i]) * 0.3; this.wave[i][this.waveAt] = this.soft[i] * 1.5; return p * 0.86; });
    }
    this.staff.forEach(({ m, pos, col, i }) => {
      const open = game.layers[i].open, c = COL[i];
      this.lit[i] += ((open ? 1 : 0) - this.lit[i]) * Math.min(1, dt * 3);
      for (let k = 0; k <= SEG; k++) {
        const d = 1.2 + (k / SEG) ** 1.5 * FAR, x = game.localX(d, LANE[i]);
        const q = Math.min(HIST - 2, d * 2), q0 = Math.floor(q), at = (o) => this.wave[i][(this.waveAt - q0 - o + HIST) % HIST];
        const w = (at(0) + (at(1) - at(0)) * (q - q0)) * this.lit[i];
        const y = 0.06 + w * 0.32, hw = 0.022 + this.lit[i] * 0.018 + w * 0.05 + d * 0.0007;
        pos.set([x - hw, y, -d, x + hw, y, -d], k * 6);
        const al = Math.min(1, (d - 1.2) / 3) * (1 - d / (FAR + 2)) * (0.3 + 0.55 * this.lit[i] + w * 0.4), b = 0.55 + 0.45 * this.lit[i] + w * 0.5;
        const R = Math.min(1, c.r * b + w * 0.3), G = Math.min(1, c.g * b + w * 0.3), B = Math.min(1, c.b * b + w * 0.3);
        col.set([R, G, B, al, R, G, B, al], k * 8);
      }
      m.geometry.attributes.position.needsUpdate = m.geometry.attributes.color.needsUpdate = true;
    });

    const alive = new Set();
    for (const n of game.notes) {
      alive.add(n.id);
      let g = this.pool.get(n.id); if (!g) this.pool.set(n.id, (g = this.makeNote(n)));
      const d = n.s - game.s, k = Math.min(1, Math.max(0, (VIEW_IN - d) / 12));
      g.position.set(game.localX(d, n.x), n.y + Math.sin(time * 2.4 + n.id) * 0.05, -d); g.scale.setScalar(0.001 + k);
      g.userData.body.rotation.y = Math.sin(time * 1.6 + n.id * 0.7) * 0.55;
      if (n.wild) {
        const near = d < 22; g.lookAt(this.cam.position); g.userData.body.rotation.y = 0;
        g.userData.ring.scale.setScalar(near ? 2.1 - n.lock * 0.9 : 0.001); g.userData.ring.material.opacity = 0.45 + n.lock * 0.55;
        g.userData.halo.scale.setScalar(3 + n.lock * 2 + Math.sin(time * 6) * 0.2);
      } else g.userData.halo.scale.setScalar(game.boost > 0 ? 2.3 : 1.5);
    }
    for (const [id, g] of this.pool) if (!alive.has(id)) { this.dropNote(g); this.pool.delete(id); }

    const gd = game.gate - game.s; this.gate.visible = gd < 60 && gd > 0.3;
    if (this.gate.visible) { this.gate.position.set(game.localX(gd, 0), 0, -gd); this.gate.scale.setScalar(1 + Math.sin(time * 5) * 0.015); }

    this.bursts = this.bursts.filter((b) => {
      b.t += dt; b.mat.opacity = Math.max(0, 1 - b.t / 0.7);
      for (const p of b.parts) { p.userData.v.y -= 5 * dt; p.position.addScaledVector(p.userData.v, dt); }
      if (b.t < 0.7) return true; b.parts.forEach((p) => this.ar.remove(p)); b.mat.dispose(); return false;
    });
  }

  render() {
    const r = this.r;
    r.setScissorTest(false); r.setClearColor(0, this.envName === 'black' ? 1 : 0); r.clear();
    if (this.envName === 'sim') { r.render(this.env, this.cam); r.clearDepth(); }
    if (this.glasses) { const { x, y, side } = this.box; r.setScissor(x, y, side, side); r.setScissorTest(true); }
    r.render(this.ar, this.cam);
    r.setScissorTest(false);
  }
}
const VIEW_IN = 70;
export { THREE };
