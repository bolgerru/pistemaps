// Writes tests/cases.json: routes computed by the reference router, for tests/check.swift to reproduce.
import { readFileSync, writeFileSync } from 'node:fs';
import { route, buildAdj, MAX_LEVEL } from '../data/route.mjs';

const d = JSON.parse(readFileSync('Sources/PisteMaps/Resources/resort.json', 'utf8'));
const adj = buildAdj(d);
let seed = 7;
const rnd = (n) => (seed = (seed * 48271) % 2147483647) % n;
const cases = [];
for (let i = 0; i < 300; i++) {
  const from = d.edges[rnd(d.edges.length)].from, to = d.edges[rnd(d.edges.length)].from;
  const skill = Object.keys(MAX_LEVEL)[i % 3];
  const r = route(d, adj, [{ node: from, cost: 0 }], [to], { skill, pass: 'both', closed: new Set() });
  cases.push({ from, to, skill: MAX_LEVEL[skill], total: r.error ? null : r.total });
}
writeFileSync('tests/cases.json', JSON.stringify(cases));
console.log(cases.filter((c) => c.total !== null).length, 'routable of', cases.length);
