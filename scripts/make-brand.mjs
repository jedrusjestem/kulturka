// Wycina zębatkę Kulturki z oficjalnego logo i generuje: logo do aplikacji (białe, przezroczyste) + ikony PWA
import sharp from 'sharp';
import { mkdirSync } from 'node:fs';

const SRC = process.argv[2]; // "KULTURKA czarna.png" – białe linie na czarnym tle
const BLUE = '#7DC9EE';

const { data, info } = await sharp(SRC).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
const W = info.width, H = info.height;
// jasność → kanał alfa (białe linie zostają, czarne tło znika)
const alpha = Buffer.alloc(W * H);
for (let i = 0; i < W * H; i++) {
  const r = data[i * 4], g = data[i * 4 + 1], b = data[i * 4 + 2], a = data[i * 4 + 3];
  alpha[i] = Math.round(((r + g + b) / 3) * (a / 255));
}
// granice zębatki: wiersze nad napisem KULTURKA (napis zaczyna się ok. 72% wysokości)
const textTop = Math.round(H * 0.71);
let x0 = W, x1 = 0, y0 = H, y1 = 0;
for (let y = 0; y < textTop; y++)
  for (let x = 0; x < W; x++)
    if (alpha[y * W + x] > 60) { x0 = Math.min(x0, x); x1 = Math.max(x1, x); y0 = Math.min(y0, y); y1 = Math.max(y1, y); }
const pad = 6;
x0 = Math.max(0, x0 - pad); y0 = Math.max(0, y0 - pad); x1 = Math.min(W - 1, x1 + pad); y1 = Math.min(textTop, y1 + pad);
const cw = x1 - x0 + 1, ch = y1 - y0 + 1, side = Math.max(cw, ch);
console.log('zębatka:', { x0, y0, cw, ch });

// białe RGBA z alfą z jasności, wykadrowane do kwadratu
const out = Buffer.alloc(side * side * 4);
const ox = Math.floor((side - cw) / 2), oy = Math.floor((side - ch) / 2);
for (let y = 0; y < ch; y++)
  for (let x = 0; x < cw; x++) {
    const a = alpha[(y0 + y) * W + (x0 + x)];
    const o = ((oy + y) * side + (ox + x)) * 4;
    out[o] = out[o + 1] = out[o + 2] = 255;
    out[o + 3] = a;
  }
const gear = sharp(out, { raw: { width: side, height: side, channels: 4 } });
const gearPng = await gear.png().toBuffer();
mkdirSync('src/assets', { recursive: true });
await sharp(gearPng).resize(512, 512).png().toFile('src/assets/kulturka-gear.png');
await sharp(gearPng).resize(512, 512).png().toFile('public/kulturka-gear.png');

// granatowa wersja (na jasne tło)
const navy = Buffer.from(out);
for (let i = 0; i < side * side; i++) { navy[i * 4] = 13; navy[i * 4 + 1] = 36; navy[i * 4 + 2] = 54; }
await sharp(navy, { raw: { width: side, height: side, channels: 4 } }).resize(512, 512).png().toFile('src/assets/kulturka-gear-navy.png');

// ikona: biała zębatka na niebieskim tle z delikatnym gradientem
async function icon(size, gearScale, rounded) {
  const bg = Buffer.from(
    `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#8fd3f3"/><stop offset="1" stop-color="#45b0e5"/></linearGradient></defs><rect width="${size}" height="${size}" ${rounded ? `rx="${size * 0.22}"` : ''} fill="url(#g)"/></svg>`
  );
  const g = await sharp(gearPng).resize(Math.round(size * gearScale), Math.round(size * gearScale)).png().toBuffer();
  return sharp(bg).composite([{ input: g, gravity: 'center' }]).png();
}
await (await icon(192, 0.78, false)).toFile('public/icon-192.png');
await (await icon(512, 0.78, false)).toFile('public/icon-512.png');
await (await icon(512, 0.62, false)).toFile('public/icon-maskable-512.png'); // margines bezpieczeństwa
await (await icon(180, 0.76, false)).toFile('public/apple-touch-icon.png'); // iPhone sam zaokrągla rogi
await (await icon(64, 0.84, true)).toFile('public/favicon.png');
await (await icon(512, 0.8, true)).toFile('public/kulturka-icon.png');
console.log('gotowe');
