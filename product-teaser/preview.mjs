// Quick stills straight from the composition (not the MP4): node preview.mjs 1 4 9 ...
import { chromium } from 'playwright';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const b = await chromium.launch({ args: ['--allow-file-access-from-files'] });
const p = await b.newPage({ viewport: { width: 1920, height: 1080 } });
await p.goto(pathToFileURL(resolve('index.html')).href);
await p.waitForLoadState('load');
for (const t of process.argv.slice(2)) {
  await p.evaluate((t) => window.teaser.renderAt(+t), t);
  await p.screenshot({ path: `${process.env.OUTDIR}/still-${t}.png` });
}
await b.close();
