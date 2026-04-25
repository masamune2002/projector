#!/usr/bin/env node
// screenshot.mjs — take a screenshot of a URL
// Usage: node /home/claude/screenshot.mjs [url] [output_path]
//   url defaults to http://localhost:5173
//   output_path defaults to /home/claude/screenshots/screenshot.png

const { chromium } = require('playwright');

const url = process.argv[2] || 'http://localhost:5173';
const output = process.argv[3] || '/home/claude/screenshots/screenshot.png';

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  await page.goto(url, { waitUntil: 'networkidle', timeout: 15000 });
  await page.screenshot({ path: output, fullPage: false });
  await browser.close();
  console.log(`Screenshot saved to ${output}`);
})();

