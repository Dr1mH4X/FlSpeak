// 用 Playwright 逐帧渲染官网首页的桌面演示窗口，再经 ffmpeg 压成 README 用的明暗两张 GIF。
// 手动或 CI 运行：bun run capture-preview（不挂在 dev/build 上）；需要 PATH 里有 ffmpeg。
// 动画时间轴用 Playwright 的假时钟推进，逐帧截图不受截图耗时影响。
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { createServer } from 'vite';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.join(root, 'public');
const PORT = 4173;
// 与 WorkspacePreview 的演示循环一致：整段循环录制成 GIF 才能无缝衔接。
const LOOP_MS = 19200;
const STEP_MS = 60;
const FRAME_COUNT = Math.round(LOOP_MS / STEP_MS);
// 原速播放：一帧对应一个采样间隔（60ms ≈ 16.7fps）。
const GIF_FPS = 1000 / STEP_MS;
// 输出分辨率取窗口的 0.8 倍，兼顾清晰度与文件体积。
const GIF_WIDTH = 704;
const GIF_HEIGHT = 472;
const SETTLE_MS = 1200;

// 逐帧截图要求过渡与入场动效状态稳定：全部压成瞬时完成。
const FREEZE_CSS = `
*, *::before, *::after {
  transition: none !important;
  animation-delay: 0s !important;
  animation-duration: 0.001s !important;
  animation-iteration-count: 1 !important;
}
`;

function encodeGif(frameDir, gifPath) {
  const input = path.join(frameDir, 'frame-%04d.png');
  const palettePath = path.join(frameDir, 'palette.png');
  const scale = `scale=${GIF_WIDTH}:${GIF_HEIGHT}:flags=lanczos`;

  execFileSync('ffmpeg', [
    '-y',
    '-loglevel',
    'error',
    '-framerate',
    String(GIF_FPS),
    '-i',
    input,
    '-vf',
    `${scale},palettegen=max_colors=128:stats_mode=diff`,
    '-frames:v',
    '1',
    palettePath,
  ]);
  execFileSync('ffmpeg', [
    '-y',
    '-loglevel',
    'error',
    '-framerate',
    String(GIF_FPS),
    '-i',
    input,
    '-i',
    palettePath,
    '-lavfi',
    `${scale}[frames];[frames][1:v]paletteuse=dither=bayer:bayer_scale=3`,
    '-loop',
    '0',
    gifPath,
  ]);
}

async function captureTheme(browser, theme) {
  const ctx = await browser.newContext({
    viewport: { width: 1440, height: 1000 },
    deviceScaleFactor: 1,
    colorScheme: theme,
    reducedMotion: 'no-preference',
  });
  await ctx.addInitScript((t) => {
    try {
      localStorage.setItem('flspeak.theme', t);
      localStorage.setItem('flspeak.lang', 'en');
    } catch {
      /* ignore */
    }
  }, theme);

  const page = await ctx.newPage();
  // 假时钟要在页面脚本之前装上，演示时间轴才会停在 0 等我们推进。
  await page.clock.install({ time: new Date('2024-01-01T00:00:00Z') });
  await page.goto(`http://127.0.0.1:${PORT}/`, {
    waitUntil: 'load',
    timeout: 60000,
  });
  const win = page.locator('.dm-win');
  await win.waitFor({ state: 'visible' });
  await page.addStyleTag({ content: FREEZE_CSS });
  await win.scrollIntoViewIfNeeded();
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(SETTLE_MS);

  const frameDir = fs.mkdtempSync(path.join(os.tmpdir(), `flspeak-${theme}-`));
  const digests = new Set();
  try {
    for (let i = 0; i < FRAME_COUNT; i += 1) {
      await page.clock.runFor(STEP_MS);
      const buffer = await win.screenshot({
        path: path.join(frameDir, `frame-${String(i).padStart(4, '0')}.png`),
        omitBackground: true,
      });
      digests.add(createHash('sha1').update(buffer).digest('hex'));
    }
    const gifPath = path.join(outDir, `readme-preview-${theme}.gif`);
    encodeGif(frameDir, gifPath);
    return { gifPath, uniqueFrames: digests.size };
  } finally {
    fs.rmSync(frameDir, { recursive: true, force: true });
    await ctx.close();
  }
}

try {
  execFileSync('ffmpeg', ['-version'], { stdio: 'ignore' });
} catch {
  throw new Error('ffmpeg not found in PATH; install it before running capture-preview');
}

const server = await createServer({
  root,
  logLevel: 'error',
  server: { port: PORT, strictPort: true, host: '127.0.0.1' },
});
await server.listen();
const browser = await chromium.launch();
try {
  for (const theme of ['light', 'dark']) {
    const { gifPath, uniqueFrames } = await captureTheme(browser, theme);
    if (uniqueFrames < FRAME_COUNT / 2) {
      throw new Error(
        `demo animation looks frozen for ${theme}: ${uniqueFrames}/${FRAME_COUNT} unique frames`
      );
    }
    const size = fs.statSync(gifPath).size;
    console.log(
      `wrote ${path.relative(root, gifPath)} (${(size / 1024 / 1024).toFixed(1)} MiB, ${uniqueFrames} unique frames)`
    );
  }
} finally {
  await browser.close();
  await server.close();
}
