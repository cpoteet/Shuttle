// node promo/render.mjs feed|wide [--at 1,2.5,40]   the whole film, or single beats as pictures
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { extname, join, normalize } from "node:path";
import { BEAT, END } from "./timeline.mjs";

const { chromium } = createRequire(join(process.cwd(), "build/promo/"))("playwright-core");
const [shape = "feed", flag, value] = process.argv.slice(2);
if (!["feed", "wide"].includes(shape)) {
  console.error(`Unknown shape "${shape}". Choose feed or wide.`);
  process.exit(2);
}
const root = process.cwd();
const sound = "build/promo/audio/final.wav";
const FPS = 60, PAGES = 4;
const types = { ".html": "text/html", ".mjs": "text/javascript", ".js": "text/javascript", ".jpg": "image/jpeg", ".woff2": "font/woff2", ".txt": "text/plain", ".wav": "audio/wav" };

const server = createServer(async (request, response) => {
  const path = normalize(decodeURIComponent(new URL(request.url, "http://x").pathname));
  try {
    const data = await readFile(join(root, path));
    response.writeHead(200, { "content-type": types[extname(path)] ?? "application/octet-stream" }).end(data);
  } catch { response.writeHead(404).end(); }
}).listen(0, "127.0.0.1");
await new Promise((done) => server.once("listening", done));

const frames = readdirSync("build/promo/app").length;
const browser = await chromium.launch({ channel: "chrome" });
const open = async () => {
  const page = await browser.newPage({ viewport: { width: 1920, height: 1350 } });
  page.on("pageerror", (error) => console.error(error.message));
  page.on("console", (message) => message.type() === "error" && console.error(message.text()));
  await page.goto(`http://127.0.0.1:${server.address().port}/promo/film.html?shape=${shape}&frames=${frames}`);
  await page.waitForFunction("window.ready", null, { timeout: 15000 });
  return page;
};
const shoot = async (page, seconds) => Buffer.from((await page.evaluate((s) => window.frame(s), seconds)).split(",")[1], "base64");

if (flag === "--at") {
  const page = await open();
  mkdirSync("build/promo/look", { recursive: true });
  for (const beat of value.split(",")) writeFileSync(`build/promo/look/${shape}-${beat}.jpg`, await shoot(page, Number(beat) * BEAT));
} else {
  const folder = `build/promo/${shape}`;
  rmSync(folder, { recursive: true, force: true });
  mkdirSync(folder, { recursive: true });
  const total = Math.round(END * BEAT * FPS);
  let next = 0;
  await Promise.all(Array.from({ length: PAGES }, async () => {
    const page = await open();
    while (next < total) {
      const first = next;
      next += 40;
      for (let i = first; i < Math.min(first + 40, total); i++) writeFileSync(`${folder}/${String(i).padStart(5, "0")}.jpg`, await shoot(page, i / FPS));
    }
  }));
  mkdirSync("promo/films", { recursive: true });
  const name = `promo/films/shuttle-promo-${shape === "wide" ? "16x9" : "4x5"}`;
  let file = `${name}.mp4`;
  for (let take = 2; existsSync(file); take++) file = `${name}-${take}.mp4`;
  await new Promise((done, fail) => spawn("ffmpeg", ["-v", "error", "-y", "-framerate", String(FPS), "-i", `${folder}/%05d.jpg`, "-i", sound,
    "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-preset", "medium", "-crf", "17", "-profile:v", "high",
    "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-shortest", "-movflags", "+faststart", file],
  { stdio: "inherit" }).on("error", fail).on("exit", (code, signal) => (code === 0 ? done() : fail(new Error(`ffmpeg stopped: ${signal ?? code}`)))));
  console.log(file);
}
await browser.close();
server.close();
