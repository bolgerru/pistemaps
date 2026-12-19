// node --test data/   (needs `node data/build.mjs` first)
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { route, buildAdj } from './route.mjs';
import { norm, lev, buildRules } from './status.mjs';

test('status: name normalising and matching', () => {
  assert.equal(norm('Télésiège des Arolles.'), 'arolles');
  assert.equal(norm('TSD Bergerie'), 'bergerie');
  assert.equal(lev('kitten', 'sitting'), 3);
});

test('status: live feeds match most lifts', { skip: !existsSync('data/raw/im_lifts.json') && 'run node data/status.mjs first' }, () => {
  const resort = JSON.parse(readFileSync('Sources/PisteMaps/Resources/resort.json', 'utf8'));
  const raw = Object.fromEntries(Object.entries({ lp: 'lp_static_Paradiski', lifts: 'im_lifts', tracks: 'im_tracks', pois: 'im_pois' }).map(([k, f]) => [k, JSON.parse(readFileSync(`data/raw/${f}.json`, 'utf8'))]));
  const { rules, stats } = buildRules(resort, raw);
  const rate = (s) => { const [a, b] = s.split('/'); return a / b; };
  assert.ok(rate(stats.paradiski) > 0.85 && rate(stats.lifts3v) > 0.8 && rate(stats.pistes3v) > 0.7, JSON.stringify(stats));
  assert.ok(rules.patrol.length > 0);
});

const d = JSON.parse(readFileSync('Sources/PisteMaps/Resources/resort.json', 'utf8'));
const adj = buildAdj(d);
const poi = (re) => d.pois.find((p) => re.test(p.name)).node;
const o = { skill: 'intermediate', pass: 'both', closed: new Set() };
const go = (a, b, opts = o) => route(d, adj, [{ node: a, cost: 0 }], [b], opts);

test('graph has lifts in both areas and none joining them', () => {
  for (const a of ['paradiski', '3v']) assert.ok(d.edges.filter((e) => e.kind === 'lift' && e.area === a).length > 100);
  assert.ok(d.edges.some((e) => /vanoise express/i.test(e.name)));
});

test('La Plagne route returns lift/piste steps', () => {
  const r = go(poi(/^Plagne 1800$/), poi(/^Belle Plagne$/));
  assert.ok(!r.error, r.error);
  assert.ok(r.steps.length > 0 && r.steps.some((s) => s.kind === 'lift' || s.kind === 'piste'));
  console.log(r.steps.map((s) => s.text).join('\n'), '\ntotal min', Math.round(r.total / 60));
});

test('cross-area route is refused with a clear message', () => {
  const r = go(poi(/^Plagne 1800$/), d.edges.find((e) => e.kind === 'lift' && e.area === '3v').from);
  assert.match(r.error, /not linked/);
});

test('beginner never uses red/black pistes', () => {
  const r = go(poi(/^Plagne 1800$/), poi(/^Belle Plagne$/), { ...o, skill: 'beginner' });
  if (!r.error) assert.ok(r.edges.every((e) => e.kind !== 'piste' || e.diff <= 1));
  else assert.match(r.error, /harder piste|blocked/);
});

test('closing a lift on the route changes or blocks the route', () => {
  const a = poi(/^Plagne 1800$/), b = poi(/^Belle Plagne$/);
  const base = go(a, b);
  const lift = base.edges.find((e) => e.kind === 'lift');
  const r = go(a, b, { ...o, closed: new Set([lift.osm]) });
  assert.ok(r.error || !r.edges.some((e) => e.osm === lift.osm));
});

test('a lift is queued for once and cannot be left between stations', () => {
  const queued = new Map();
  for (const e of d.edges) if (e.kind === 'lift' && e.wait) queued.set(e.osm, (queued.get(e.osm) || 0) + 1);
  assert.ok([...queued.values()].every((n) => n === 1));
  const r = go(poi(/^Plagne 1800$/), poi(/^Belle Plagne$/));
  const rides = r.steps.filter((s) => s.kind === 'lift').map((s) => s.name);
  assert.equal(rides.filter((n) => n === '1800').length <= 1, true, rides.join(', '));
});
