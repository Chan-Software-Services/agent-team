// Serve prod-mongo's MCP server over stdio: the body of toolkits/prod-mongo/scripts/start-server.mjs.
//
//   await startProdMongo({ name, reference, database, root, repositories })
//
// `reference` is the 1Password secret reference of a connection string, `database` the one
// database every tool works on, `root` the backups folder, written from ~/ (PROD_MONGO_ROOT
// replaces it, for the tests only), and `repositories` the names (owner/name) of the repository
// whose migrations a rehearsal runs and whose invariants an integrity check reads. Before it
// answers MCP's initialize it, in order: refuses any argument; finds mongodump on PATH and reads
// its version, so no 1Password prompt is spent on a launch that cannot back up; imports the pinned MCP SDK and MongoDB driver; reads the connection
// string with readSecrets (op-secret.mjs), checked as prod-read's is. On any failure it exits 1
// with one `<name>: <reason>` line on stderr, never holding the value.
// The value lives only in this function's closure, never in process.env: no child gets it but
// mongodump, through the FIFO backup.mjs feeds it. Every child is started with childEnv()
// (children.mjs), and every child's or the driver's error text reaches an answer only through
// scrubbed, applied where that text enters a Refusal (refusal.mjs), or to the whole message of an
// error that is not one. The umask is 077, so every file and directory it or a child makes is its user's alone.
// Its tools: backup (backup.mjs), list-backups (list.mjs), restore-drill (drill.mjs, which runs
// toolkits/prod-mongo/scripts/restore-drill.mjs through bin/team-heavy), rehearse-migrations
// (rehearse.mjs, which runs scripts/rehearse.mjs the same way, in the server's working directory,
// the session's worktree) and prepare-undo (undo.mjs, which reads production and prepares a
// command for Daniel, never running it), each checking the root against root.mjs's rules before
// it touches it, and check-integrity (integrity.mjs, which reads the invariants file of the
// repository's checkout, the working directory, and runs it read-only on production), and
// diff-backups (diff.mjs, which reads two of the dumps and no database).
// One long call runs at a time: a backup, a restore-drill or a rehearse-migrations while any of
// them runs is refused at once; list-backups, prepare-undo, check-integrity and diff-backups take
// no such lock. A long tool sends a progress notification per step when the call carries a
// progressToken. A tool's run gives its answer's text, or { text, isError } for an answer that is
// an error in its own form.
import { connectionStringRefusal } from "../mongodb-mcp.mjs";
import { readSecrets } from "../op-secret.mjs";
import { scrubber, toolVersion } from "./children.mjs";
import { takeBackup } from "./backup.mjs";
import { diffBackups, diffInput } from "./diff.mjs";
import { drillTool } from "./drill.mjs";
import { checkIntegrity, integrityInput } from "./integrity.mjs";
import { kept, listing } from "./list.mjs";
import { rehearseInput, rehearseTool } from "./rehearse.mjs";
import { Refusal } from "./refusal.mjs";
import { backupsRoot, checkRoot } from "./root.mjs";
import { prepareUndo, undoInput } from "./undo.mjs";

export async function startProdMongo({ name, reference, database, root: configuredRoot, repositories }) {
  const fail = (reason) => {
    process.stderr.write(`${name}: ${reason}\n`);
    process.exit(1);
  };

  if (process.argv.length > 2) fail("takes no arguments");
  process.umask(0o077);

  const { version: mongodumpVersion, reason } = toolVersion("mongodump");
  if (reason) fail(reason);

  let sdk;
  try {
    sdk = await importSdk();
  } catch {
    fail("the pinned MCP SDK or MongoDB driver is not installed: run servers/install");
  }

  const [value] = readSecrets(name, [reference], connectionStringRefusal);
  const scrubbed = scrubber(value);
  const { root, home, shown } = backupsRoot(configuredRoot);

  const tools = [
    {
      name: "backup",
      description:
        `Dump the ${database} database into a new folder under ${shown(root)}, named for the UTC time it started, ` +
        "and check the dump against the database's own counts taken before and after it. Answers the folder, each collection's " +
        "document count and the size, never a document. A dump that does not match is removed. Takes no input.",
      inputSchema: { type: "object", properties: {}, additionalProperties: false },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      long: true,
      run: ({ progress }) =>
        takeBackup({ MongoClient: sdk.MongoClient, value, database, root, mongodump: { command: "mongodump", version: mongodumpVersion }, scrubbed, shown, progress }),
    },
    {
      name: "list-backups",
      description:
        `List the dumps under ${shown(root)}, newest first: each one's collections, documents, size, whether it was verified, ` +
        "its newest restore drill's verdict and what was derived from it; then any other entry there (a hand-made dump, " +
        `one a killed backup left unfinished) by name and size; the total, and the dumps past the rule that keeps the newest ${kept} ` +
        "verified ones, for Daniel to delete by hand. Reads only the folder, no database, and sets it to mode 0700 when it is looser. Takes no input.",
      inputSchema: { type: "object", properties: {}, additionalProperties: false },
      annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      long: false,
      run: () => {
        const { real, note, missing } = checkRoot(root, { shown });
        return listing({ real, shownRoot: shown(root), note, missing });
      },
    },
    {
      name: "restore-drill",
      description:
        `Prove a dump under ${shown(root)} restores: restore it into a throwaway local MongoDB (in memory, on the loopback only, ` +
        "behind a password of its own, removed at the end on every path), compare each collection's document count and index names " +
        "with the dump's manifest, and record the verdict in the dump's folder. Answers PASS or FAIL, each collection that did not " +
        "match, the time taken and that nothing was left running; never a document. Never reaches the production database. It runs " +
        "through the machine's heavy-run lock, waiting up to 20 minutes for it, and answers that the machine is busy when it is still held.",
      inputSchema: {
        type: "object",
        properties: {
          backup: { type: "string", description: "The backup's name, its UTC start as list-backups gives it (2026-11-08T142305Z); the newest verified backup when left out." },
        },
        additionalProperties: false,
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      long: true,
      run: ({ input, progress }) => drillTool({ input, root, shown, scrubbed, progress }),
    },
    {
      name: "rehearse-migrations",
      description:
        `Rehearse a release's migrations on a dump under ${shown(root)}: build the back-end of ${repositories[0]} at the commit named, ` +
        "restore the dump into a throwaway local MongoDB, and run each migration script against it, in order, in a container with no " +
        "route to production or the internet: with --dry-run first when the script takes one, stopping at a dry run that wrote anything " +
        "or a run that exited non-zero, and naming the steps not run. Answers each run's exit code and time and, per collection, the counts before and after " +
        "and the ids of the documents it added, removed or changed, with the top-level fields it changed; never a document, and never a " +
        "line of a script's output, which goes to logs in the dump's folder for Daniel to read. Removes the MongoDB, the network and " +
        "the image at the end on every path. Runs only in a checkout of that repository, through the machine's heavy-run lock, waiting " +
        "up to 20 minutes for it, and answers that the machine is busy when it is still held.",
      inputSchema: rehearseInput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      long: true,
      run: ({ input, progress }) => rehearseTool({ input, root, shown, scrubbed, progress, repositories }),
    },
    {
      name: "prepare-undo",
      description:
        `Prepare, for Daniel to run, the command that puts one document or one collection of ${database} back as a dump under ${shown(root)} holds it, ` +
        "and say what it would change on production now: for one document, whether production's is the same, changed (naming the top-level fields) " +
        "or gone, or was created since the dump; for a collection, the counts in production and in the dump, the ids the restore would put back, " +
        "revert and lose, and the index names it would add or drop. Reads production through the read user and writes nothing there; never runs the " +
        "command, a mongoimport or mongorestore that takes Daniel's own connection string at a read -rs prompt. Writes the document to import and the " +
        "full lists in the dump's folder, never into the answer.",
      inputSchema: undoInput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
      long: false,
      run: ({ input }) => prepareUndo({ MongoClient: sdk.MongoClient, BSON: sdk.BSON, value, database, root, shown, scrubbed, input }),
    },
    {
      name: "check-integrity",
      description:
        `Run the invariants saved in ${repositories[0]}'s back-end/integrity/invariants.json, read at the ref named (origin/main, what production runs, ` +
        `when left out), against ${database} on production through the read user, read-only: each invariant is an aggregation pipeline whose every ` +
        "output document is one violation. Answers the commit read and, per invariant, PASS, or FAIL with the count (>10,000 past the cap) and at most 50 " +
        "ids of the documents that break it, or the error it ran into; never a document. Refuses, before it connects, a malformed file and any invariant " +
        "that could write or run code on the server. Runs only in a checkout of that repository.",
      inputSchema: integrityInput,
      annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      long: false,
      run: ({ input, progress }) => checkIntegrity({ MongoClient: sdk.MongoClient, BSON: sdk.BSON, value, database, scrubbed, input, progress, repositories }),
    },
    {
      name: "diff-backups",
      description:
        `Compare two verified dumps under ${shown(root)}, reading only their files, no database: per collection the documents in each, the ids added, ` +
        "removed and changed (at most 50 each), the top-level fields that changed and the indexes added and removed, a collection only one of them holds " +
        "named whole; never a document. Writes every id to diffs/<from>.json in the newer dump's folder. Compares the newest verified dump with the one " +
        "before it unless told otherwise.",
      inputSchema: diffInput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      long: false,
      run: ({ input }) => diffBackups({ BSON: sdk.BSON, database, root, shown, input }),
    },
  ];

  let running = null;
  const server = new sdk.Server({ name, version: "0.1.0" }, { capabilities: { tools: {} } });
  server.setRequestHandler(sdk.ListToolsRequestSchema, async () => ({
    tools: tools.map(({ name: toolName, description, inputSchema, annotations }) => ({ name: toolName, description, inputSchema, annotations })),
  }));
  server.setRequestHandler(sdk.CallToolRequestSchema, async ({ params }, extra) => {
    // Every path from ~/, since the home's own path holds the account's name. A Refusal's message
    // is the server's own sentence, whose child or driver text was scrubbed where it entered, so
    // only an error of anything else is scrubbed here.
    const refuse = (message) => ({ content: [{ type: "text", text: `${params.name}: ${message.replaceAll(`${home}/`, "~/")}` }], isError: true });
    const tool = tools.find((candidate) => candidate.name === params.name);
    if (!tool) return refuse(`not a tool of ${name}`);
    const input = params.arguments ?? {};
    const unknown = Object.keys(input).filter((key) => !Object.hasOwn(tool.inputSchema.properties, key));
    if (unknown.length) return refuse(`takes no ${unknown.join(" or ")}`);
    if (tool.long && running) return refuse(`a ${running} is already running`);

    const token = params._meta?.progressToken;
    let step = 0;
    const progress = (message) => {
      step += 1;
      if (token === undefined) return;
      extra.sendNotification({ method: "notifications/progress", params: { progressToken: token, progress: step, message } }).catch(() => {});
    };
    if (tool.long) running = tool.name;
    try {
      const answer = await tool.run({ input, progress });
      if (typeof answer === "string") return { content: [{ type: "text", text: answer }] };
      return { content: [{ type: "text", text: answer.text.replaceAll(`${home}/`, "~/") }], ...(answer.isError ? { isError: true } : {}) };
    } catch (error) {
      if (error instanceof Refusal) return refuse(`failed: ${error.message}`);
      return refuse(`failed: ${scrubbed(error?.message ?? error)}`);
    } finally {
      if (tool.long) running = null;
    }
  });
  process.stdin.on("end", () => process.exit(0));
  await server.connect(new sdk.StdioServerTransport());
}

async function importSdk() {
  const [{ Server }, { StdioServerTransport }, { ListToolsRequestSchema, CallToolRequestSchema }, { MongoClient, BSON }] = await Promise.all([
    import("@modelcontextprotocol/sdk/server/index.js"),
    import("@modelcontextprotocol/sdk/server/stdio.js"),
    import("@modelcontextprotocol/sdk/types.js"),
    import("mongodb"),
  ]);
  return { Server, StdioServerTransport, ListToolsRequestSchema, CallToolRequestSchema, MongoClient, BSON };
}

