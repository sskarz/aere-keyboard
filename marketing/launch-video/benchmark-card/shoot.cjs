const { chromium } = require('playwright');
(async () => {
  const b = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {});
  const p = await b.newPage({ viewport: { width: 1600, height: 1040 }, deviceScaleFactor: Number(process.argv[2] || 2) });
  await p.goto('file://' + __dirname + '/index.html');
  await p.evaluate(() => document.fonts.ready);
  await p.waitForTimeout(300);
  const h = await p.evaluate(() => document.querySelector('footer').getBoundingClientRect().bottom);
  console.log('content bottom', h);
  await p.screenshot({ path: process.argv[3] || 'aere-benchmarks.png' });
  await b.close();
})();
