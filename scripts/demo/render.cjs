// Renders scripts/demo/demo.html frame by frame.
//   node render.cjs out.mp4            whole video (30 fps, 1920x1080, H.264)
//   node render.cjs shots/ 3 14 25     stills at the given seconds
//   PLATFORMS=out node render.cjs …   end card with Windows and Linux as available (default: coming soon)
// Needs Playwright (npm i playwright; npx playwright install chromium) and ffmpeg.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const path = require('path');
(async () => {
  const [out, ...times] = process.argv.slice(2);
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  await page.goto('file://' + path.join(__dirname, 'demo.html') + '?render&platforms=' + (process.env.PLATFORMS === 'out' ? 'out' : 'soon'));
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(500);
  if (times.length) {
    for (const t of times) { await page.evaluate(t => seek(t), +t); await page.screenshot({ path: path.join(out, `t${t}.png`) }); }
  } else {
    const fps = 30, total = await page.evaluate(() => TOTAL);
    const ff = spawn('ffmpeg', ['-y', '-f', 'image2pipe', '-framerate', String(fps), '-i', '-', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '18', '-preset', 'slow', out], { stdio: ['pipe', 'ignore', 'inherit'] });
    for (let f = 0; f < total * fps; f++) {
      await page.evaluate(t => seek(t), f / fps);
      ff.stdin.write(await page.screenshot({ type: 'jpeg', quality: 95 }));
    }
    ff.stdin.end(); await new Promise(r => ff.on('close', r));
  }
  await browser.close();
})();
