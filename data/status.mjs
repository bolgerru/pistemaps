// Links the resorts' live-status feeds to OSM way ids -> Sources/PisteMaps/Resources/status.json.
// Paradiski: Lumiplay. All of the 3 Vallées: the Itinemap feed behind les3vallees.com.
// Run: node data/status.mjs [--refresh]   (--refresh re-downloads the feeds used for matching)
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dist } from './build.mjs';

export const LUMIPLAY = 'https://public.lumiplay.link/interactive-map/v1/map/49e0e3f9-d0a6-40c1-858e-6afeca4e7b75';
export const ITINEMAP = 'https://api.itinemap.com/app/44/41';
const FILES = { lp: `${LUMIPLAY}/staticPoiData?lang=en`, lifts: `${ITINEMAP}/get-lifts`, tracks: `${ITINEMAP}/get-tracks`, pois: `${ITINEMAP}/get-pois` };
const RAW = { lp: 'data/raw/lp_static_Paradiski.json', lifts: 'data/raw/im_lifts.json', tracks: 'data/raw/im_tracks.json', pois: 'data/raw/im_pois.json' };
const LP_LEVEL = { GREEN: 0, BLUE: 1, RED: 2, BLACK: 3 };
const IM_LEVEL = { 70: 1, 71: 2, 72: 3, 73: 3 }; // Itinemap has no separate green id

export const norm = (s) =>
  s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
    .replace(/\b(telesiege|telecabine|telepherique|teleski|tsd|tsf|tc|tk|tph|ts|tb|funitel|funiculaire|tapis|piste|de|la|le|les|du|des|d|l)\b/g, ' ')
    .replace(/[^a-z0-9]+/g, ' ').trim();

export function lev(a, b) {
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) for (let j = 1; j <= b.length; j++)
    d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
  return d[a.length][b.length];
}

// OSM ways from resort.json edges: {osm, kind, name, diff, area, len, pts}
export function waysOf(resort) {
  const w = new Map(), seen = new Set();
  for (const e of resort.edges) {
    if (!e.osm || !e.coords || (e.kind !== 'lift' && e.kind !== 'piste')) continue;
    const k = `${e.osm}-${Math.min(e.from, e.to)}-${Math.max(e.from, e.to)}`;
    if (seen.has(k)) continue; // two-way connections are stored twice
    seen.add(k);
    const len = e.coords.reduce((s, p, i) => (i ? s + dist(e.coords[i - 1], p) : 0), 0);
    const x = w.get(e.osm) || { osm: e.osm, kind: e.kind, name: e.name, diff: e.diff, area: e.area, len: 0, pts: [] };
    x.len += len;
    x.pts.push(...e.coords);
    w.set(e.osm, x);
  }
  return [...w.values()].filter((x) => x.name);
}

const nameHit = (cands, name) => {
  const n = norm(name || '');
  if (n.length < 2) return [];
  const exact = cands.filter((w) => norm(w.name) === n);
  if (exact.length) return exact;
  const tol = n.length >= 8 ? 2 : 1;
  return cands.filter((w) => { const m = norm(w.name); return m && (lev(m, n) <= tol || (Math.min(m.length, n.length) >= 5 && (m.includes(n) || n.includes(m)))); });
};

// Paradiski (Lumiplay has no GPS): match on name, then level or length.
export function matchLumiplay(it, ways) {
  const kind = it.type === 'LIFT' ? 'lift' : it.type === 'LINK' || (it.type === 'TRAIL' && it.trailType === 'DOWNHILL_SKIING') ? 'piste' : null;
  if (!kind) return [];
  let hit = nameHit(ways.filter((w) => w.area === 'paradiski' && w.kind === kind), it.name);
  if (kind === 'piste' && LP_LEVEL[it.trailLevel] !== undefined) {
    const same = hit.filter((w) => w.diff === LP_LEVEL[it.trailLevel]);
    if (same.length) hit = same;
  }
  if (kind === 'lift' && hit.length > 1 && it.length) // several lifts share a name: keep the closest in length
    hit = [...hit].sort((a, b) => Math.abs(a.len - it.length) - Math.abs(b.len - it.length)).filter((w) => Math.abs(w.len - it.length) / it.length < 0.35).slice(0, 1);
  return hit.map((w) => w.osm);
}

const near = (pts, p) => Math.min(...pts.map((q) => dist(q, p)));
const latlon = (pt) => [pt.coordinates[1], pt.coordinates[0]];

// 3 Vallées (Itinemap has GPS ends): lifts match on geometry, pistes on name + being close.
export function matchItinemap(it, kind, ways) {
  if (!it.start || !it.end) return [];
  const [a, b] = [latlon(it.start), latlon(it.end)];
  const c = ways.filter((w) => w.area === '3v' && w.kind === kind);
  if (kind === 'lift') {
    const geo = c.filter((w) => near(w.pts, a) < 120 && near(w.pts, b) < 120 && w.len > dist(a, b) * 0.6 && w.len < dist(a, b) * 1.6);
    if (geo.length) {
      const named = nameHit(geo, it.name);
      return (named.length ? named : [geo.sort((x, y) => near(x.pts, a) + near(x.pts, b) - near(y.pts, a) - near(y.pts, b))[0]]).map((w) => w.osm);
    }
    return nameHit(c, it.name).filter((w) => near(w.pts, a) < 400 || near(w.pts, b) < 400).map((w) => w.osm);
  }
  let hit = nameHit(c, it.name).filter((w) => near(w.pts, a) < 500 || near(w.pts, b) < 500);
  const same = hit.filter((w) => w.diff === IM_LEVEL[it.level] || (it.level === 70 && w.diff === 0));
  return (same.length ? same : hit).map((w) => w.osm);
}

// Ski-patrol phone numbers from the feed's first-aid points.
export function patrolPosts(pois) {
  return pois.flatMap((p) => {
    const phone = /first aid|secours/i.test(p.name || '') && (p.details?.desc || '').match(/\b0\d(?:[ .]?\d\d){4}\b/)?.[0];
    if (!phone || !p.coords) return [];
    const [lat, lon] = latlon(p.coords);
    return [{ name: p.name.replace(/^First aid post - /i, ''), phone, lat, lon }];
  });
}

export function buildRules(resort, raw) {
  const ways = waysOf(resort), hours = {};
  const collect = (items, idOf, match, hoursOf) => {
    const out = {};
    for (const it of items) {
      const ids = match(it);
      if (!ids.length) continue;
      out[idOf(it)] = ids;
      const h = hoursOf(it);
      if (h) for (const osm of ids) // several items on one way: keep the widest window
        hours[osm] = hours[osm] ? [h[0] < hours[osm][0] ? h[0] : hours[osm][0], h[1] > hours[osm][1] ? h[1] : hours[osm][1]] : h;
    }
    return out;
  };
  const lpItems = raw.lp.items.map((i) => i.data).filter((d) => d.type === 'LIFT' || d.type === 'LINK' || d.trailType === 'DOWNHILL_SKIING');
  const imHours = (i) => i.openingHour && i.closingHour ? [i.openingHour.slice(0, 5), i.closingHour.slice(0, 5)] : null;
  const lumiplay = collect(lpItems, (i) => i.id, (i) => matchLumiplay(i, ways), (i) => i.openingTimesTheoretic?.[0] && [i.openingTimesTheoretic[0].beginTime, i.openingTimesTheoretic[0].endTime]);
  const lifts = collect(raw.lifts, (i) => i.id, (i) => matchItinemap(i, 'lift', ways), imHours);
  const tracks = collect(raw.tracks, (i) => i.id, (i) => matchItinemap(i, 'piste', ways), imHours);
  const n = (o) => Object.keys(o).length;
  return {
    rules: { lumiplay: { url: `${LUMIPLAY}/dynamicPoiData?lang=en`, rules: lumiplay }, itinemap: { base: ITINEMAP, lifts, tracks }, hours, patrol: patrolPosts(raw.pois) },
    stats: { paradiski: `${n(lumiplay)}/${lpItems.length}`, lifts3v: `${n(lifts)}/${raw.lifts.length}`, pistes3v: `${n(tracks)}/${raw.tracks.length}` },
  };
}

if (process.argv[1]?.endsWith('status.mjs')) {
  for (const [k, url] of Object.entries(FILES)) {
    if (!process.argv.includes('--refresh') && existsSync(RAW[k])) continue;
    const r = await fetch(url);
    if (!r.ok) throw new Error(`${k}: HTTP ${r.status}`);
    writeFileSync(RAW[k], await r.text());
  }
  const resort = JSON.parse(readFileSync('Sources/PisteMaps/Resources/resort.json', 'utf8'));
  const raw = Object.fromEntries(Object.entries(RAW).map(([k, f]) => [k, JSON.parse(readFileSync(f, 'utf8'))]));
  const { rules, stats } = buildRules(resort, raw);
  writeFileSync('Sources/PisteMaps/Resources/status.json', JSON.stringify(rules));
  console.log(stats, Object.keys(rules.hours).length, 'ways with hours,', rules.patrol.length, 'patrol posts');
}
