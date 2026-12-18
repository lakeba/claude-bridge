// Draws website/assets/demo-thumb.jpg (the README's picture): the poster with a play button and the length.
//   node thumb.cjs demo-poster.jpg demo-thumb.jpg 74
const { chromium } = require('playwright');
const fs = require('fs');
(async () => {
  const [poster, out, secs] = process.argv.slice(2);
  const img = 'data:image/jpeg;base64,' + fs.readFileSync(poster).toString('base64');
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1280, height: 720 } });
  await page.setContent(`<body style="margin:0;width:1280px;height:720px;background:url(${img}) center/cover;font:600 32px -apple-system,Helvetica,sans-serif;color:#fff">
    <div style="position:absolute;inset:0;background:linear-gradient(transparent 60%,rgba(0,0,0,.55))"></div>
    <div style="position:absolute;left:576px;top:296px;width:128px;height:128px;border-radius:50%;background:#fff;display:grid;place-items:center;box-shadow:0 12px 40px rgba(0,0,0,.4)">
      <svg width="46" height="46" viewBox="0 0 24 24" fill="#c9643c"><path d="M8 5.5v13l11-6.5z"/></svg></div>
    <div style="position:absolute;left:42px;bottom:30px;display:flex;align-items:center;gap:12px">
      <svg width="30" height="30" viewBox="0 0 24 24" fill="#fff"><path d="M6 4v16l14-8z"/></svg>Watch the demo · ${secs} seconds</div></body>`);
  await page.screenshot({ path: out, type: 'jpeg', quality: 88 });
  await browser.close();
})();
