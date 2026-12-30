// Makes the App Store's pictures (ios/store/<locale>/kawanav-N.jpg) from the raw screenshots of the CI job
// "Store screenshots": node ios/scripts/store-pictures.js <folder with de/ and en/> . Needs Playwright.
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');

const raw = process.argv[2], store = path.join(__dirname, '..', 'store');
const W = 1290, H = 2796;
const shots = [
  ['trip', ['Kurvige Rundkurse', 'Länge wählen und losfahren'], ['Winding round trips', 'Choose a length and ride']],
  ['go', ['Klar geführt', 'Große Anzeige und Sprachansagen'], ['Clear directions', 'A large display and a voice']],
  ['limit', ['Limits im Blick', 'Auch das nächste, bevor es beginnt'], ['Speed limits', 'The next one too, before it begins']],
  ['search', ['Auch ohne Netz', 'Karte, Suche und Routen auf dem iPhone'], ['Works offline', 'Map, search and routes on the iPhone']],
  ['plan', ['Plane, wie du fährst', 'Länge, Richtung und bis zu zehn Zwischenziele'], ['Plan it your way', 'Length, direction and up to ten places']],
  ['home', ['Der Pfeil im Cockpit', 'Für kompatible Kawasaki mit TFT-Display'], ['Arrow on the dash', 'For compatible Kawasakis with a TFT']],
  ['bike', ['Alles im Blick', 'Werte live und aus dem Cockpit'], ['Your bike at a glance', 'Live values and those from the dash']],
  ['ride', ['Jede Fahrt dabei', 'Strecke, Tempo und Schräglage'], ['Every ride kept', 'Distance, speed and lean angle']],
];
// one road through all the pictures, behind the phones
const road = Array.from({ length: shots.length + 1 }, (_, i) => {
  const x = i * W, y = i % 2 ? 700 : 2250;
  return i === 0 ? `M ${-W} 700 C ${-W / 2} 700 ${-W / 2} ${y} 0 ${y}` : `S ${x - W / 2} ${y} ${x} ${y}`;
}).join(' ');

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: W, height: H } });
  for (const [locale, dir, at] of [['de-DE', 'de', 1], ['en-US', 'en', 2]]) {
    for (const [i, shot] of shots.entries()) {
      const image = fs.readFileSync(path.join(raw, dir, shot[0] + '.png')).toString('base64');
      const [title, under] = shot[at];
      await page.setContent(`<!DOCTYPE html><style>
        body { margin: 0; width: ${W}px; height: ${H}px; overflow: hidden; background: #17191b; color: #fff; font-family: 'Inter Display', Inter; text-align: center }
        svg { position: absolute; left: ${-i * W}px; top: 0 }
        header { position: absolute; left: 60px; right: 60px; top: 150px }
        h1 { margin: 0; font-size: 116px; line-height: 1.05; font-weight: 800; letter-spacing: -3px }
        p { margin: 30px 0 0; font-size: 52px; font-weight: 500; color: #c4cacf }
        img { position: absolute; left: 135px; top: 520px; width: 1020px; border-radius: 130px; box-shadow: 0 0 0 14px #000, 0 0 0 18px #5a6067, 0 50px 120px #000a }
        </style><svg width="${shots.length * W}" height="${H}" fill="none"><path d="${road}" stroke="#30353a" stroke-width="430"/><path d="${road}" stroke="#6cbf47" stroke-width="120"/></svg>
        <header><h1>${title}</h1><p>${under}</p></header><img src="data:image/png;base64,${image}">`);
      await page.waitForFunction(() => document.images[0].complete);
      await page.screenshot({ path: path.join(store, locale, `kawanav-${i + 1}.jpg`), type: 'jpeg', quality: 88 });
    }
  }
  await browser.close();
})();
