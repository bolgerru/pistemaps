// Reference router. Swift's Router.swift is a line-for-line port of route(). Pure functions, no I/O.
import { dist } from './build.mjs';

export const MAX_LEVEL = { beginner: 1, intermediate: 2, advanced: 3 };
const GAP = 'Paradiski and 3 Vallées are not linked by lift. Allow about 1h30 by road (Moûtiers).';

// opts: { skill, pass: 'paradiski'|'3v'|'both', closed: Set<osmId> }
const allowed = (e, o, relax) =>
  !(e.osm && o.closed?.has(e.osm)) &&
  !(e.kind === 'piste' && !relax && e.diff > MAX_LEVEL[o.skill]) &&
  !(e.kind === 'lift' && o.pass !== 'both' && e.area !== o.pass);

class Heap { // binary min-heap of [cost, node]
  a = [];
  push(x) { const a = this.a; a.push(x); let i = a.length - 1; while (i && a[(i - 1) >> 1][0] > a[i][0]) { [a[i], a[(i - 1) >> 1]] = [a[(i - 1) >> 1], a[i]]; i = (i - 1) >> 1; } }
  pop() {
    const a = this.a, top = a[0], last = a.pop();
    if (a.length) { a[0] = last; let i = 0; for (;;) { let m = i; for (const c of [2 * i + 1, 2 * i + 2]) if (c < a.length && a[c][0] < a[m][0]) m = c; if (m === i) break; [a[i], a[m]] = [a[m], a[i]]; i = m; } }
    return top;
  }
  get size() { return this.a.length; }
}

export const nearestNodes = (data, p, n = 3, maxM = 400) =>
  data.nodes.map((q, i) => [i, dist(p, q)]).filter(([, d]) => d <= maxM).sort((a, b) => a[1] - b[1]).slice(0, n).map(([node, d]) => ({ node, cost: d * 1.5 }));

const areaOf = (data, node) => (data.nodes[node][0] > 45.47 ? 'paradiski' : '3v');

function dijkstra(data, adj, starts, targets, o, relax) {
  const dist_ = new Map(), prev = new Map(), h = new Heap();
  for (const s of starts) { dist_.set(s.node, s.cost); h.push([s.cost, s.node]); }
  while (h.size) {
    const [c, u] = h.pop();
    if (c > dist_.get(u)) continue;
    if (targets.has(u)) { const path = []; for (let e = prev.get(u); e; e = prev.get(e.from)) path.push(e); return { total: c, path: path.reverse(), end: u }; }
    for (const e of adj[u] || []) {
      if (!allowed(e, o, relax)) continue;
      const nc = c + e.secs + (e.wait || 0);
      if (nc < (dist_.get(e.to) ?? Infinity)) { dist_.set(e.to, nc); prev.set(e.to, e); h.push([nc, e.to]); }
    }
  }
  return null;
}

export function buildAdj(data) {
  const adj = {};
  for (const e of data.edges) (adj[e.from] ||= []).push(e);
  return adj;
}

export function route(data, adj, starts, targets, o) {
  const t = new Set(targets);
  if (!starts.length) return { error: 'No piste or lift within 400 m of the start point.' };
  const sa = areaOf(data, starts[0].node), ta = areaOf(data, [...t][0]);
  if (sa !== ta) return { error: GAP };
  let r = dijkstra(data, adj, starts, t, o, false);
  if (r) return { ...r, steps: steps(r.path), edges: r.path };
  r = dijkstra(data, adj, starts, t, o, true);
  if (r) return { error: `Only possible via a harder piste: ${r.path.filter((e) => e.kind === 'piste' && e.diff > MAX_LEVEL[o.skill]).map((e) => e.name || 'unnamed').join(', ')}` };
  return { error: 'Route blocked by closed lifts/pistes, or no connection found.' };
}

const DIFF = ['green', 'blue', 'red', 'black'];
// Merge consecutive edges of the same kind+name into one human step.
export function steps(path) {
  const out = [];
  for (const e of path) {
    const last = out[out.length - 1];
    if (last && last.kind === e.kind && last.name === e.name && e.kind !== 'walk') { last.secs += e.secs + (e.wait || 0) - (e.kind === 'lift' ? e.wait : 0); last.m += e.len || 0; last.diff = Math.max(last.diff ?? 0, e.diff ?? 0); continue; }
    out.push({ kind: e.kind, name: e.name, secs: e.secs + (e.wait || 0), diff: e.diff, lift: e.lift });
  }
  return out.map((s) => ({
    ...s,
    text: s.kind === 'lift' ? `Take ${s.name || 'lift'} (≈${Math.round(s.secs / 60)} min incl. wait)` : s.kind === 'piste' ? `Ski ${s.name || 'piste'} (${DIFF[s.diff]}, ≈${Math.round(s.secs / 60)} min)` : `Walk (≈${Math.max(1, Math.round(s.secs / 60))} min)`,
  }));
}

export const findEdges = (data, kind, re) => data.edges.filter((e) => e.kind === kind && re.test(e.name || ''));
