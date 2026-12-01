import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { rename, rm } from 'node:fs/promises';
import { resolve } from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { pathToFileURL } from 'node:url';
import { chromium } from 'playwright';

const [audio, ...extraArgs] = process.argv.slice(2);
if (extraArgs.length) throw new Error('Usage: node render.mjs [local-audio-file]');

const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH,
  args: ['--allow-file-access-from-files'],
});
const temporaryOutput = resolve(`.teaser-${randomUUID()}.mp4`);

try {
  const context = await browser.newContext({ serviceWorkers: 'block' });
  await context.route(/^https?:\/\//, (route) => route.abort());
  const page = await context.newPage();
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error));
  await page.goto(pathToFileURL(resolve('index.html')).href);

  const { width, height, duration, fps } = await page.evaluate(() => {
    const config = window.teaser;
    if (typeof config?.renderAt !== 'function') {
      throw new Error('index.html must define window.teaser.renderAt(seconds)');
    }
    const { width, height, duration, fps } = config;
    return { width, height, duration, fps };
  });
  const frameCount = Math.round(duration * fps);
  const validDimensions = [width, height].every((value) => Number.isInteger(value) && value > 0 && value % 2 === 0);
  const validTiming = Number.isInteger(fps) && fps > 0 && fps <= 60 &&
    duration >= 5 && duration <= 30 && Math.abs(frameCount - duration * fps) < 1e-6;
  if (!validDimensions || !validTiming) {
    throw new Error('Use positive even dimensions, 5–30 seconds, and a whole frame count at 1–60 fps');
  }

  await page.setViewportSize({ width, height });
  await page.evaluate(async () => {
    await document.fonts.ready;
    for (const font of document.fonts) {
      if (font.status === 'error') throw new Error(`Could not load font ${font.family}`);
    }
    await Promise.all([...document.images].map((image) => image.decode()));
  });

  async function* frames() {
    for (let frame = 0; frame < frameCount; frame++) {
      await page.evaluate((second) => window.teaser.renderAt(second), frame / fps);
      if (pageErrors.length) throw pageErrors[0];
      yield await page.screenshot({ type: 'png' });
    }
  }

  const input = ['-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'png', '-i', 'pipe:0'];
  const sound = audio
    ? ['-i', resolve(audio), '-map', '0:v:0', '-map', '1:a:0', '-c:a', 'aac', '-af', 'apad', '-shortest']
    : ['-an'];
  const encoder = spawn('ffmpeg', [
    '-hide_banner', '-loglevel', 'error', ...input, ...sound, '-c:v', 'libx264',
    '-crf', '17', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', temporaryOutput,
  ], { stdio: ['pipe', 'ignore', 'inherit'] });
  const encoded = new Promise((resolveExit, rejectExit) => {
    encoder.once('error', rejectExit);
    encoder.once('close', (code, signal) => {
      if (code === 0) resolveExit();
      else rejectExit(new Error(`FFmpeg failed (${signal ?? code})`));
    });
  });
  try {
    await Promise.all([encoded, pipeline(Readable.from(frames()), encoder.stdin)]);
  } catch (error) {
    encoder.kill();
    await encoded.catch(() => {});
    throw error;
  }
  await rename(temporaryOutput, 'teaser.mp4');
  console.log(`Rendered teaser.mp4 (${width}×${height}, ${duration}s, ${fps} fps)`);
} finally {
  await Promise.all([browser.close(), rm(temporaryOutput, { force: true })]);
}
