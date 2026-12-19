// Downloads raw OSM data (Overpass) for both ski areas into data/raw/. Run: node data/fetch.mjs
import { mkdirSync, writeFileSync } from 'node:fs';

const areas = { paradiski: '45.45,6.60,45.66,6.92', '3v': '45.25,6.47,45.46,6.70' };
const q = (bb) => `[out:json][timeout:180];(
way[~"^piste:type$"~"^(downhill|connection|nordic)$"](${bb});
way[aerialway~"^(gondola|cable_car|chair_lift|mixed_lift|drag_lift|t-bar|j-bar|platter|rope_tow|magic_carpet)$"](${bb});
way[railway=funicular](${bb});
node[aerialway=station](${bb});
node[amenity~"^(restaurant|bar|cafe|toilets)$"](${bb});
node[tourism=alpine_hut](${bb});
);out body;>;out skel qt;`;

mkdirSync('data/raw', { recursive: true });
for (const [name, bb] of Object.entries(areas)) {
  const res = await fetch('https://overpass-api.de/api/interpreter', {
    method: 'POST',
    body: 'data=' + encodeURIComponent(q(bb)),
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': 'pistemaps-personal/0.1' },
  });
  if (!res.ok) throw new Error(`${name}: HTTP ${res.status}`);
  const j = await res.json();
  writeFileSync(`data/raw/${name}.json`, JSON.stringify(j));
  console.log(name, j.elements.length, 'elements');
}
