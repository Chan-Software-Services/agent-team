// The prod-read server, as Claude Code starts it from ../.mcp.json: the pinned MongoDB MCP server,
// read-only, on the read user's connection string from 1Password. See servers/mongodb-mcp.mjs.
import { startMongodbMcp } from "../../../servers/mongodb-mcp.mjs";

await startMongodbMcp({
  name: "prod-read",
  // An ops launch, and the assistant's read session (bin/claude-assistant-read).
  roles: ["ops", "assistant-read"],
  reference: "op://agent-team/conventioner-prod-read/uri",
  settings: {
    MDB_MCP_READ_ONLY: "true",
    // The server's default is secondaryPreferred, and a lagging secondary would answer the read
    // before or after a write with old data. A read preference in the connection string wins.
    MDB_MCP_READ_PREFERENCE: "primary",
    // By name, operation type or category: no second connection, no Atlas, Atlas Local or
    // assistant tools, no export (it writes files) and no server logs.
    MDB_MCP_DISABLED_TOOLS: "connect,list-connections,export,mongodb-logs,atlas,atlas-local,assistant",
  },
});
