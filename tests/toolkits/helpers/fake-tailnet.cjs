// Preloaded (NODE_OPTIONS=--require) into a command under test: a TCP connection to a tailnet
// address (100.64.0.0/10's first /16) goes nowhere real. What it meets is what the JSON file
// FAKE_TAILNET holds under `connects`, by "address:port": "connected", "refused" or an error code
// of its own; an address it does not name never answers. Each one is appended to
// FAKE_TAILNET's sibling connects.log.
const net = require("node:net");
const { syncBuiltinESMExports } = require("node:module");
const { appendFileSync, readFileSync } = require("node:fs");
const { dirname, join } = require("node:path");

const real = net.connect;

function fake({ host, port }) {
  const socket = new net.Socket();
  const { connects = {} } = JSON.parse(readFileSync(process.env.FAKE_TAILNET, "utf8"));
  appendFileSync(join(dirname(process.env.FAKE_TAILNET), "connects.log"), `${host}:${port}\n`);
  const met = connects[`${host}:${port}`];
  if (met === "connected") process.nextTick(() => socket.emit("connect"));
  else if (met) {
    const code = met === "refused" ? "ECONNREFUSED" : met;
    process.nextTick(() => socket.emit("error", Object.assign(new Error(`connect ${code} ${host}:${port}`), { code })));
  }
  return socket;
}

net.connect = net.createConnection = function (...args) {
  return /^100\.64\./.test(args[0]?.host) ? fake(args[0]) : real.apply(this, args);
};
syncBuiltinESMExports();
