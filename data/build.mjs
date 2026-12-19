// Raw OSM -> routing graph (Sources/PisteMaps/Resources/resort.json). Run: node data/build.mjs
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';

const LIFT = { gondola: 5, cable_car: 8, chair_lift: 4, mixed_lift: 4, drag_lift: 3, 't-bar': 3, 'j-bar': 3, platter: 3, rope_tow: 3, magic_carpet: 1, funicular: 8 };
const WAIT = { gondola: 180, cable_car: 300, funicular: 300, chair_lift: 180, mixed_lift: 180 }; // others: 120
const PISTE_SPEED = [6, 6, 8, 9]; // m/s by level 0..3
const LEVEL = { novice: 0, easy: 1, intermediate: 2, advanced: 3, expert: 3, freeride: 3 };
// shortcut: area = latitude split (Paradiski north of it, 3V south), fine because the areas are ~10 km apart.
export const AREA_LAT = 45.47;

const mPerLat = 111320;
export const dist = (a, b) => Math.hypot((a[0] - b[0]) * mPerLat, (a[1] - b[1]) * mPerLat * Math.cos((a[0] * Math.PI) / 180));
const len = (c) => c.reduce((s, p, i) => (i ? s + dist(c[i - 1], p) : 0), 0);

function simplify(c, tol = 5) { // Douglas-Peucker
  if (c.length < 3) return c;
  let [mx, mi] = [0, 0];
  const [a, b] = [c[0], c[c.length - 1]];
  for (let i = 1; i < c.length - 1; i++) {
    const d = segDist(c[i], a, b);
    if (d > mx) [mx, mi] = [d, i];
  }
  if (mx <= tol) return [a, b];
  return [...simplify(c.slice(0, mi + 1), tol).slice(0, -1), ...simplify(c.slice(mi), tol)];
}
function segDist(p, a, b) {
  const k = Math.cos((p[0] * Math.PI) / 180);
  const [px, py, ax, ay, bx, by] = [p[1] * k, p[0], a[1] * k, a[0], b[1] * k, b[0]];
  const [dx, dy] = [bx - ax, by - ay];
  const t = dx || dy ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy))) : 0;
  return Math.hypot(px - ax - t * dx, py - ay - t * dy) * mPerLat;
}
function parseDuration(s) { // OSM duration: "mm", "hh:mm" or "hh:mm:ss"
  if (!s) return null;
  const p = s.split(':').map(Number);
  if (p.some(isNaN)) return null;
  return p.length === 1 ? p[0] * 60 : p.length === 2 ? p[0] * 3600 + p[1] * 60 : p[0] * 3600 + p[1] * 60 + p[2];
}

export function build(rawFiles) {
  const nodes = new Map(), ways = new Map();
  for (const raw of rawFiles) for (const e of raw.elements) {
    if (e.type === 'node') nodes.set(e.id, { ...nodes.get(e.id), ...e });
    else if (e.type === 'way') ways.set(e.id, e);
  }
  const ll = (id) => [nodes.get(id).lat, nodes.get(id).lon];
  const ele = (id) => parseFloat(nodes.get(id)?.tags?.ele);

  const pistes = [], lifts = [], nordic = [];
  for (const w of ways.values()) {
    const t = w.tags || {};
    if (t.area === 'yes' || w.nodes.length < 2 || w.nodes.some((n) => !nodes.has(n))) continue;
    const pt = t['piste:type'];
    if (pt === 'nordic') nordic.push({ name: t.name || '', coords: simplify(w.nodes.map(ll), 8).map(r5) });
    else if (pt === 'downhill' || pt === 'connection') pistes.push(w);
    else if (LIFT[t.aerialway] && t.aerialway !== 'station') lifts.push(w);
    else if (t.railway === 'funicular') lifts.push(w);
  }

  // Build the way list with direction fixes.
  let flips = 0;
  const wl = [...pistes.map((w) => ({ w, kind: 'piste' })), ...lifts.map((w) => ({ w, kind: 'lift' }))].map(({ w, kind }) => {
    let ns = w.nodes;
    const [e0, e1] = [ele(ns[0]), ele(ns[ns.length - 1])];
    if (!isNaN(e0) && !isNaN(e1) && Math.abs(e0 - e1) > 5 && (kind === 'piste' ? e0 < e1 : e0 > e1)) { ns = [...ns].reverse(); flips++; }
    return { w, kind, ns };
  });

  const uses = new Map();
  for (const { ns } of wl) for (const n of new Set(ns)) uses.set(n, (uses.get(n) || 0) + 1);

  const nodeIdx = new Map(), gnodes = [];
  const gi = (id) => { if (!nodeIdx.has(id)) { nodeIdx.set(id, gnodes.length); gnodes.push(ll(id)); } return nodeIdx.get(id); };
  const edges = [];
  const add = (e) => edges.push({ id: edges.length, ...e });

  for (const { w, kind, ns } of wl) {
    const t = w.tags;
    const type = kind === 'lift' ? (t.aerialway || 'funicular') : t['piste:type'];
    const lvl = LEVEL[t['piste:difficulty']] ?? 2;
    const both = kind === 'piste' && (type === 'connection' || t['piste:oneway'] === 'no');
    let s = 0;
    const whole = len(ns.map(ll));
    for (let i = 1; i < ns.length; i++) {
      // Pistes split wherever ways meet. Lifts only at a mapped mid-station: you can't step off a chair where a piste passes under it.
      const stop = kind === 'lift' ? nodes.get(ns[i]).tags?.aerialway === 'station' : uses.get(ns[i]) >= 2;
      if (i < ns.length - 1 && !stop) continue;
      const first = s === 0;
      const seg = ns.slice(s, i + 1);
      s = i;
      if (seg[0] === seg[seg.length - 1]) continue;
      const coords = simplify(seg.map(ll));
      const L = len(seg.map(ll));
      const base = { osm: w.id, name: t.name || t.ref || '', coords: coords.map(r5) };
      const [a, b] = [gi(seg[0]), gi(seg[seg.length - 1])];
      if (kind === 'lift') {
        const dur = parseDuration(t.duration);
        const secs = Math.round(dur ? (dur * L) / whole : L / LIFT[type]); // the duration tag covers the whole way
        add({ ...base, from: a, to: b, kind: 'lift', lift: type, secs, wait: first ? (WAIT[type] ?? 120) : 0 }); // one queue per ride
      } else {
        const secs = Math.round(L / (type === 'connection' ? 4 : PISTE_SPEED[lvl]));
        add({ ...base, from: a, to: b, kind: 'piste', diff: lvl, secs });
        if (both) add({ ...base, coords: [...base.coords].reverse(), from: b, to: a, kind: 'piste', diff: lvl, secs });
      }
    }
  }

  // Snap: connect lift ends (40/80 m) and dangling piste ends (25 m) to nearby graph nodes with walk edges.
  const CELL = 0.0015, grid = new Map();
  const key = (p) => `${Math.floor(p[0] / CELL)},${Math.floor(p[1] / CELL)}`;
  gnodes.forEach((p, i) => { const k = key(p); (grid.get(k) || grid.set(k, []).get(k)).push(i); });
  const near = (i) => {
    const [cy, cx] = key(gnodes[i]).split(',').map(Number);
    const r = [];
    for (let y = cy - 1; y <= cy + 1; y++) for (let x = cx - 1; x <= cx + 1; x++)
      for (const j of grid.get(`${y},${x}`) || []) if (j !== i) r.push([j, dist(gnodes[i], gnodes[j])]);
    return r.sort((p, q) => p[1] - q[1]);
  };
  const deg = new Map();
  for (const e of edges) { deg.set(e.from, (deg.get(e.from) || 0) + 1); deg.set(e.to, (deg.get(e.to) || 0) + 1); }
  const linked = new Set();
  const walk = (i, j, d) => {
    const k = i < j ? `${i}-${j}` : `${j}-${i}`;
    if (linked.has(k)) return;
    linked.add(k);
    const secs = Math.round((d / 1) * 1.5);
    add({ osm: 0, name: '', from: i, to: j, kind: 'walk', secs });
    add({ osm: 0, name: '', from: j, to: i, kind: 'walk', secs });
  };
  const direct = new Set(edges.map((e) => `${Math.min(e.from, e.to)}-${Math.max(e.from, e.to)}`));
  for (const e of [...edges]) {
    if (e.kind === 'lift') for (const n of [e.from, e.to]) {
      const c = near(n).filter(([j]) => !direct.has(`${Math.min(n, j)}-${Math.max(n, j)}`));
      const within = c.filter(([, d]) => d <= 40);
      for (const [j, d] of within.length ? within : c.slice(0, 1).filter(([, d]) => d <= 80)) walk(n, j, d);
    }
  }
  for (const [n, d] of deg) if (d === 1) {
    const c = near(n).find(([j, dd]) => dd <= 25 && !direct.has(`${Math.min(n, j)}-${Math.max(n, j)}`));
    if (c) walk(n, c[0], c[1]);
  }

  // Areas + connectivity stats.
  for (const e of edges) e.area = gnodes[e.from][0] > AREA_LAT ? 'paradiski' : '3v';
  const uf = gnodes.map((_, i) => i);
  const find = (x) => (uf[x] === x ? x : (uf[x] = find(uf[x])));
  for (const e of edges) uf[find(e.from)] = find(e.to);
  const comp = new Map();
  for (const e of edges) comp.set(find(e.from), (comp.get(find(e.from)) || 0) + 1);
  const mainComps = [...comp.values()].sort((a, b) => b - a).slice(0, 4);

  // POIs
  const pois = [];
  for (const n of nodes.values()) {
    const t = n.tags;
    const toilet = t?.amenity === 'toilets';
    if (!(t?.name || toilet) || !(t.amenity || t.tourism === 'alpine_hut' || t.aerialway === 'station')) continue;
    const p = [n.lat, n.lon];
    let best = -1, bd = 300;
    gnodes.forEach((g, i) => { const d = dist(p, g); if (d < bd) [bd, best] = [d, i]; });
    if (best >= 0) pois.push({ name: t.name || 'Toilets', type: t.aerialway ? 'station' : t.amenity || 'hut', lat: r5(n.lat), lon: r5(n.lon), node: best });
  }

  return { nodes: gnodes.map(r5), edges, nordic, pois, stats: { flips, mainComps, nodes: gnodes.length, edges: edges.length, lifts: edges.filter((e) => e.kind === 'lift').length, pistes: edges.filter((e) => e.kind === 'piste').length, walk: edges.filter((e) => e.kind === 'walk').length } };
}
const r5 = (x) => (Array.isArray(x) ? x.map(r5) : Math.round(x * 1e5) / 1e5);

if (process.argv[1]?.endsWith('build.mjs')) {
  const files = ['paradiski', '3v'].map((n) => JSON.parse(readFileSync(`data/raw/${n}.json`, 'utf8')));
  const out = build(files);
  out.builtAt = new Date().toISOString();
  const dir = 'Sources/PisteMaps/Resources';
  mkdirSync(dir, { recursive: true });
  writeFileSync(`${dir}/resort.json`, JSON.stringify(out));
  console.log(out.stats);
  const liftsBy = (a) => out.edges.filter((e) => e.kind === 'lift' && e.area === a).length;
  console.log('lift edges  paradiski:', liftsBy('paradiski'), ' 3v:', liftsBy('3v'));
  console.log('size KB', Math.round(JSON.stringify(out).length / 1024));
}
