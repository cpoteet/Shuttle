// The made-up repos, sessions and runs the working window shows.
(() => {
  const now = Date.now();
  const ago = (minutes) => now - minutes * 60_000;

  const folders = [
    { id: "none", name: "No folder", thread: 4 },
    { id: "storefront", name: "storefront", thread: 0 },
    { id: "web", name: "web-app", thread: 1 },
    { id: "api", name: "api", thread: 2 },
    { id: "ingest", name: "ingest", thread: 3 },
  ];

  const diff = (text) => text.replace(/^\n/, "").replace(/\n$/, "").split("\n").map((line) => [line[0] ?? " ", line.slice(2)]);
  const file = (name, text) => {
    const lines = diff(text);
    return { name, diff: lines, add: lines.filter(([kind]) => kind === "+").length, cut: lines.filter(([kind]) => kind === "-").length };
  };
  const files = {
    session: file("src/auth/session.ts", `
+ let inFlight: Promise<Token> | null = null;
  export async function refresh() {
-   const token = await api.refreshToken();
-   store.set(token);
-   return token;
+   inFlight ??= api.refreshToken()
+     .then((token) => { store.set(token); return token; })
+     .finally(() => { inFlight = null; });
+   return inFlight;`),
    invoiceDate: file("src/invoice/date.ts", `
  export function invoiceDate(iso: string) {
-   return format(new Date(iso), "MMMM d");
+   const [year, month, day] = iso.split("-").map(Number);
+   return format(new Date(year, month - 1, day), "MMMM d");
  }`),
    ci: file(".github/workflows/ci.yml", `
        - run: npm ci
        - run: npm test
+       - run: npm test
+         env:
+           TZ: America/Los_Angeles`),
    limiter: file("src/middleware/rateLimit.ts", `
+ export const rateLimit = (limit: number, seconds: number) =>
+   async (req: Request, res: Response, next: NextFunction) => {
+     const key = \`limit:\${callerOf(req)}\`;
+     const count = await redis.incr(key);
+     if (count === 1) await redis.expire(key, seconds);
+     if (count <= limit) return next();
+     res.set("Retry-After", String(await redis.ttl(key)));
+     res.status(429).json({ error: "rate_limited" });
+   };`),
    server: file("src/server.ts", `
  app.use(requestId());
+ app.use("/v1", rateLimit(100, 60));
  app.use("/v1", publicRoutes);`),
    playwright: file("playwright.config.ts", `
  export default defineConfig({
-   workers: 1,
+   workers: 4,
+   fullyParallel: true,
    use: { baseURL: "http://localhost:3000" },`),
    database: file("tests/e2e/database.ts", `
  export const test = base.extend({
-   db: async ({}, use) => use(await connect("e2e")),
+   db: async ({}, use, info) => {
+     const db = await connect(\`e2e_\${info.parallelIndex}\`);
+     await db.migrate();
+     await use(db);
+   },
  });`),
    reader: file("ingest/reader.py", `
- def read_all(urls):
-     return [parse(requests.get(url).text) for url in urls]
+ async def read(client, url, limit):
+     async with limit:
+         return parse((await client.get(url)).text)
+ 
+ async def read_all(urls):
+     limit = asyncio.Semaphore(20)
+     async with httpx.AsyncClient() as client:
+         return await asyncio.gather(*(read(client, url, limit) for url in urls))`),
    cli: file("ingest/cli.py", `
  def run(args):
-     rows = read_all(args.urls)
+     rows = asyncio.run(read_all(args.urls))
      write(rows, args.out)`),
    exportCommand: file("src/commands/export.ts", `
    .option("--out <file>", "write to a file")
+   .option("--json", "print JSON instead of a table")
    .action(async (options) => {
      const rows = await loadRows();
-     print(table(rows));
+     print(options.json ? JSON.stringify(rows, null, 2) : table(rows));
    });`),
    exportTest: file("src/commands/export.test.ts", `
+ it("prints JSON with --json", async () => {
+   const out = await run(["export", "--json"]);
+   expect(JSON.parse(out)).toEqual(sampleRows);
+ });`),
  };

  const search = (text) => ({ kind: "search", text });
  const read = (text) => ({ kind: "read", text });
  const edit = (key) => ({ kind: "edit", text: files[key].name, add: files[key].add, cut: files[key].cut });
  const run = (text, out) => ({ kind: "command", text, out });

  const sessions = [
    {
      id: "refresh", folder: "storefront", agent: "claude", title: "Fix logout on token refresh", state: "approval", since: ago(12), card: "edit",
      items: [
        { user: "Two requests refreshing the token at once log the user out. There’s a failing test for it." },
        { time: "48s", isOpen: true, rows: [search("refreshToken"), read("src/auth/session.ts"), run("npm test -- session", "✕ refreshes once for parallel requests\n  expected 1 call to refreshToken, got 2")] },
        { reply: "It’s a race: the second refresh revokes the first. They should share one." },
      ],
      checklist: ["Reproduce the logout", "Share one refresh", "Run the session tests", "Check the types"], done: 1,
      stats: { tokens: "212K", cache: "91%", active: "48s", add: 0, cut: 0 },
    },
    {
      id: "limit", folder: "api", agent: "claude", title: "Rate limit the public API", state: "question", since: ago(4), card: "limit",
      items: [
        { user: "Add rate limiting to everything under /v1. 100 requests a minute." },
        { time: "31s", isOpen: true, rows: [read("src/server.ts"), read("src/middleware/index.ts"), search("ioredis")] },
        { reply: "Redis already holds your sessions, so the counters can live there too." },
      ],
      checklist: ["Read the server setup", "Write the rate limiter", "Put it on /v1", "Test the limit"], done: 1,
      stats: { tokens: "74K", cache: "89%", active: "31s", add: 0, cut: 0 },
    },
    {
      id: "async", folder: "ingest", agent: "codex", title: "Port the importer to async", state: "working", since: ago(3),
      items: [
        { user: "Port the importer to asyncio. The command line has to stay the same." },
        { time: "1m 04s", isOpen: true, rows: [read("ingest/reader.py"), read("ingest/cli.py"), run("pytest -q", "61 passed in 48.20s")] },
        { reply: "The tests pass before I start. Only `read_all` waits on the network, so that’s the part to change." },
      ],
      steps: ["Editing ingest/reader.py", "Running pytest -q", "Editing ingest/cli.py", "Running ruff check ingest"],
      checklist: ["Run the tests as they are", "Make read_all async", "Keep the command line", "Compare the timing"], done: 1,
      stats: { tokens: "146K", cache: "88%", active: "3m 02s", add: 0, cut: 0 },
      endsIn: 46,
      end: { time: "3m 51s", isOpen: true, rows: [edit("reader"), edit("cli"), run("pytest -q", "61 passed in 6.90s"), run("ruff check ingest", "All checks passed!")], reply: "`read_all` now fetches 20 files at a time. The command line takes the same arguments, and the tests went from 48 seconds to 7.", files: ["reader", "cli"] },
    },
    {
      id: "e2e", folder: "api", agent: "claude", title: "Speed up the e2e suite", state: "working", since: ago(6),
      items: [
        { user: "The e2e suite takes 19 minutes. Get it under 8 without dropping a test." },
        { time: "1m 15s", isOpen: true, rows: [run("npx playwright test --list | tail -1", "Total: 214 tests in 38 files"), read("playwright.config.ts"), edit("playwright"), edit("database")] },
        { reply: "All 214 tests shared one worker and one database. Each worker now gets its own, and the full suite is running in the background." },
      ],
      steps: ["Waiting for npm run test:e2e", "Reading test-results/timings.json", "Waiting for npm run test:e2e"],
      checklist: ["List the tests", "Give each worker a database", "Run four at a time", "Compare the timing"], done: 3,
      task: { title: "npm run test:e2e", done: 87, total: 214, unit: "tests passed", startedAt: ago(4) },
      stats: { tokens: "97K", cache: "90%", active: "1m 15s", add: 7, cut: 2 },
      endsIn: 64,
      end: { time: "2m 04s", isOpen: true, rows: [run("npm run test:e2e", "214 passed (5m 12s)")], reply: "5 minutes 12 seconds, down from 19 minutes. All 214 tests ran and passed.", files: ["playwright", "database"] },
    },
    {
      id: "invoice", folder: "web", agent: "codex", title: "Invoices dated a day early", state: "finished", since: ago(9),
      items: [
        { user: "Customers in the US see the wrong day on their invoices. It’s always one day early." },
        { time: "52s", isOpen: true, rows: [read("src/invoice/date.ts"), run("TZ=America/Los_Angeles npm test -- invoice", "✕ prints the invoice date\n  expected \"March 6\", got \"March 5\""), edit("invoiceDate"), edit("ci"), run("TZ=America/Los_Angeles npm test", "✓ 128 passed")] },
        { reply: "`new Date(\"2027-03-06\")` means midnight UTC, which is still March 5 in Los Angeles. The date is now built from its parts, and CI also runs the tests in that time zone." },
        { files: ["invoiceDate", "ci"] },
      ],
      checklist: ["Reproduce the wrong day", "Build the date from its parts", "Test in a US time zone on CI"], done: 3,
      stats: { tokens: "61K", cache: "86%", active: "52s", add: 5, cut: 1 },
    },
    {
      id: "port", folder: "none", agent: "claude", title: "What’s using port 3000?", state: "idle", since: ago(125),
      items: [
        { user: "Something is already on port 3000. How do I see what it is?" },
        { reply: "This names the process, and says how long it’s been running:" },
        { code: "lsof -ti tcp:3000 -sTCP:LISTEN | xargs ps -o pid,etime,command -p", language: "bash", out: "  PID  ELAPSED COMMAND\n48213 02:14:09 node server.js" },
      ],
      stats: { tokens: "12K", cache: "81%", active: "9s", add: 0, cut: 0 },
    },
  ];

  const runs = {
    allowEdit: {
      steps: [
        { pill: "Editing src/auth/session.ts", ms: 900, row: edit("session") },
        { pill: "Running npm test -- session", ms: 2100, done: 2, row: run("npm test -- session", "✓ refreshes once for parallel requests\n✓ 14 passed") },
        { pill: "Running npm run typecheck", ms: 1600, done: 3, row: run("npm run typecheck", "✓ no errors") },
      ],
      time: "26s",
      reply: "Fixed. Parallel requests now wait for the same refresh. The failing test passes, and so do the other 13.",
      files: ["session"],
    },
    limit: (choice) => ({
      steps: [
        { pill: "Writing src/middleware/rateLimit.ts", ms: 1500, row: edit("limiter") },
        { pill: "Editing src/server.ts", ms: 900, done: 2, row: edit("server") },
        { pill: "Running npm test -- rateLimit", ms: 2000, done: 3, row: run("npm test -- rateLimit", "✓ allows 100 requests a minute\n✓ answers 429 with Retry-After\n✓ 9 passed") },
      ],
      time: "1m 12s",
      reply: `Everything under \`/v1\` is limited to 100 requests a minute, counted by ${choice}. Over that, it answers \`429\` with \`Retry-After\`.`,
      files: ["limiter", "server"],
    }),
    example: {
      stats: { tokens: "58K", cache: "87%" },
      checklist: ["Find the export command", "Add --json", "Add a test", "Run the export tests"],
      steps: [
        { pill: "Searching for export", ms: 900, row: search("command(\"export\")") },
        { pill: "Reading src/commands/export.ts", ms: 900, row: read("src/commands/export.ts") },
        { pill: "Editing src/commands/export.ts", ms: 1300, done: 1, row: edit("exportCommand") },
        { pill: "Editing src/commands/export.test.ts", ms: 1100, done: 2, row: edit("exportTest") },
        { pill: "Running npm test -- export", ms: 1900, done: 3, row: run("npm test -- export", "✓ prints a table by default\n✓ prints JSON with --json\n✓ 7 passed") },
      ],
      time: "34s",
      reply: "`export --json` prints the same rows as JSON. Without the flag nothing changes. I added a test for it.",
      files: ["exportCommand", "exportTest"],
    },
  };

  const sideAnswers = {
    refresh: ["Why does the second refresh log them out?", "The server revokes the old refresh token as soon as it’s used. The second request still sends the old one, gets refused, and the app treats that as a logout."],
    limit: ["What happens if Redis is down?", "As planned so far, the request would fail with it. Letting requests through when Redis doesn’t answer is one more line. Ask for it in the session itself."],
    async: ["Why 20 at a time?", "It’s a guess that keeps you under the source’s limit of 25 connections, which ingest/README.md mentions."],
    e2e: ["Why not eight workers?", "Each one runs its own copy of the server. Four is what fits in the 8 GB your CI machine has."],
    invoice: ["Are old invoices wrong too?", "Only on screen. The stored dates were right, so old invoices show the right day as well now."],
    port: ["How do I stop it?", "kill, with the number under PID. If it’s your dev server, stopping it in its own terminal is cleaner."],
  };

  window.Shuttle.demo = { folders, files, sessions, runs, sideAnswers, example: "Add a --json flag to the export command", lookup: "midnight" };
})();
