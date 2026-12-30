// Renders every App Store screenshot, then the contact sheet.
//
//   cd marketing/app-store-screenshots/src && npm install && npm run render
//   node render.cjs [shot-name-filter] [--only iphone-6.9,iphone-6.3,iphone-duo]
//
// Uses the Google Chrome installed on this Mac (playwright-core drives it; nothing is downloaded at render time).
// Fonts are the Mac's own New York, SF Rounded and Noteworthy, read from /System/Library/Fonts.
const path = require('path');
const fs = require('fs');
const { execFileSync } = require('child_process');

let chromium;
try { ({ chromium } = require('playwright-core')); } catch (e) { ({ chromium } = require('playwright')); }

const ROOT = path.resolve(__dirname, '..');

// iPhone: every shot in shots/, in file order, at each size.
const IPHONE = [
  { dir: 'iphone-6.9', width: 1320, height: 2868 }, // iPhone with Dynamic Island, large display
  { dir: 'iphone-6.3', width: 1206, height: 2622 }, // iPhone with Dynamic Island, medium display (required)
];

// iPhone Duo: one upload of 10, 5 on the closed outer display (portrait) and 5 unfolded (landscape), in this order.
// The file names are the upload order; each shot's page lays itself out for the size it's rendered at.
const CLOSED = { width: 1398, height: 2034 };
const OPEN = { width: 2853, height: 2007 };
const DUO = [
  { shot: '01-dictate-in-any-app', size: OPEN },
  { shot: '02-say-it-messy', size: CLOSED },
  { shot: '03-edit-with-your-voice', size: OPEN },
  { shot: '05-fix-it-in-one-tap', size: CLOSED },
  { shot: '09-keys-drawn-by-hand', size: OPEN },
  { shot: '04-punctuation-out-loud', size: CLOSED },
  { shot: '08-six-languages', size: OPEN },
  { shot: '06-never-lose-a-dictation', size: CLOSED },
  { shot: '07-dictate-from-anywhere', size: OPEN },
  { shot: '10-your-voice-stays-on-your-iphone', size: CLOSED },
];
const duoName = (d, i) => String(i + 1).padStart(2, '0') + d.shot.slice(2) + '.png';

async function shoot(browser, shot, size, out) {
  const page = await browser.newPage({ viewport: { width: size.width, height: size.height }, deviceScaleFactor: 1 });
  await page.goto('file://' + path.join(__dirname, 'shots', shot + '.html'));
  await page.waitForFunction(() => window.__ready === true, null, { timeout: 30000 });
  const err = await page.evaluate(() => window.__error || null);
  if (err) throw new Error(shot + ': ' + err);
  await page.waitForTimeout(150);
  await page.screenshot({ path: out });
  await page.close();
  console.log('wrote', path.relative(ROOT, out));
}

(async () => {
  const args = process.argv.slice(2);
  const onlyIdx = args.indexOf('--only');
  const only = onlyIdx >= 0 ? args[onlyIdx + 1].split(',') : null;
  const filter = args.find((a, i) => !a.startsWith('--') && (onlyIdx < 0 || i !== onlyIdx + 1));
  const shots = fs.readdirSync(path.join(__dirname, 'shots')).filter(f => /^\d\d-.*\.html$/.test(f)).sort()
    .map(f => f.replace(/\.html$/, '')).filter(s => !filter || s.includes(filter));

  const browser = await chromium.launch({ channel: 'chrome', args: ['--allow-file-access-from-files'] });
  const written = [];
  for (const t of IPHONE.filter(t => !only || only.includes(t.dir))) {
    fs.mkdirSync(path.join(ROOT, t.dir), { recursive: true });
    for (const s of shots) {
      const out = path.join(ROOT, t.dir, s + '.png');
      await shoot(browser, s, t, out);
      written.push(out);
    }
  }
  if (!only || only.includes('iphone-duo')) {
    const dir = path.join(ROOT, 'iphone-duo');
    fs.mkdirSync(dir, { recursive: true });
    if (!filter) for (const f of fs.readdirSync(dir)) if (f.endsWith('.png')) fs.unlinkSync(path.join(dir, f));
    for (const [i, d] of DUO.entries()) {
      if (filter && !d.shot.includes(filter)) continue;
      const out = path.join(dir, duoName(d, i));
      await shoot(browser, d.shot, d.size, out);
      written.push(out);
    }
  }

  // Opaque, 8-bit RGB, sRGB-tagged PNGs (App Store Connect rejects alpha).
  if (written.length) execFileSync('swift', [path.join(__dirname, 'tools', 'flatten.swift'), ...written], { stdio: 'inherit' });

  // Contact sheet: the whole set in order, one row per device.
  if (!filter && !only) {
    const page = await browser.newPage({ viewport: { width: 3000, height: 1000 }, deviceScaleFactor: 1 });
    await page.goto('file://' + path.join(__dirname, 'contact.html'));
    await page.evaluate(duo => window.render(duo), DUO.map((d, i) => ({ file: duoName(d, i), closed: d.size === CLOSED })));
    await page.waitForFunction(() => window.__ready === true, null, { timeout: 30000 });
    const out = path.join(ROOT, 'contact-sheet.png');
    await page.screenshot({ path: out, fullPage: true });
    execFileSync('swift', [path.join(__dirname, 'tools', 'flatten.swift'), out], { stdio: 'inherit' });
    console.log('wrote contact-sheet.png');
  }
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
