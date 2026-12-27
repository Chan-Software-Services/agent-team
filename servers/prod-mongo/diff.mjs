// What diff-backups answers: two verified dumps under the root compared collection by collection,
// by counts, ids, top-level field names and index names, from the dumps' files alone.
//
//   diffInput                                        the tool's input schema
//   diffBackups({ BSON, database, root, shown, input })
//                                                    the answer, once <to>/diffs/<from>.json
//                                                    (0600) holds the comparison with every id;
//                                                    `shown` writes a path from ~/

import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import { compareDatabases, changeLine, differs, fitted, snapshotDump } from "./changes.mjs";
import { count, plural } from "./dump.mjs";
import { listRoot } from "./list.mjs";
import { Refusal } from "./refusal.mjs";
import { checkRoot, dumpByStamp, stampPattern } from "./root.mjs";

const stamped = (description) => ({ type: "string", pattern: stampPattern.source, description });

export const diffInput = {
  type: "object",
  properties: {
    from: stamped("The older backup's name, as list-backups gives it (2026-11-08T142305Z). Left out, the verified one before `to`."),
    to: stamped("The newer backup's name. Left out, the newest verified one."),
  },
  additionalProperties: false,
};

// The verified dump the input names, or when it names none the newest verified one older than
// `before` (any, without one).
function pick({ real, shownRoot, database, given, before }) {
  let stamp = given;
  if (stamp === undefined) {
    const older = listRoot(real).dumps.find((dump) => dump.verified && (before === undefined || dump.stamp < before));
    if (!older) throw new Refusal(`${shownRoot} holds no verified backup${before === undefined ? "" : ` older than ${before}`}: a diff needs two`);
    stamp = older.stamp;
  }
  const dump = dumpByStamp(real, stamp, shownRoot);
  if (dump.manifest.database !== database) {
    throw new Refusal(`${shownRoot}/${dump.stamp} is a dump of ${JSON.stringify(String(dump.manifest.database)).slice(0, 40)}, not of ${database}`);
  }
  return dump;
}

const documents = (n) => plural(n, "document");

// A collection (or view) only one dump holds, named whole.
const whole = (how, type, held) => `${how} whole (a ${type}${held === null ? "" : ` of ${documents(held)}`})`;

function line(comparison, most) {
  const { collection, before, after, created, dropped } = comparison;
  if (created && !dropped) return `- ${collection}: ${whole("added", created, after)}`;
  if (dropped && !created) return `- ${collection}: ${whole("removed", dropped, before)}`;
  return changeLine(comparison, most);
}

export async function diffBackups({ BSON, database, root, shown, input }) {
  const { real, note, missing } = checkRoot(root, { shown });
  const shownRoot = shown(root);
  if (missing) throw new Refusal(`${shownRoot} holds no verified backup: a diff needs two`);
  const to = pick({ real, shownRoot, database, given: input.to });
  const from = pick({ real, shownRoot, database, given: input.from, before: to.stamp });
  if (from.stamp >= to.stamp) throw new Refusal(`from (${from.stamp}) must be older than to (${to.stamp})`);

  const snapshot = ({ folder }) => snapshotDump(join(folder, "dump", database), BSON);
  const collections = compareDatabases(await snapshot(from), await snapshot(to));
  mkdirSync(join(to.folder, "diffs"), { recursive: true, mode: 0o700 });
  const written = { from: from.stamp, to: to.stamp, database, collections };
  writeFileSync(join(to.folder, "diffs", `${from.stamp}.json`), `${JSON.stringify(written, null, 2)}\n`, { mode: 0o600 });

  const changed = collections.filter(differs);
  const same = collections.filter((comparison) => !differs(comparison));
  const heading = changed.length ? `${count(changed.length)} of ${plural(collections.length, "collection")} differ` : "no collection differs";
  return fitted((most) =>
    [
      `${shownRoot}/${to.stamp} compared with ${shownRoot}/${from.stamp}, the older: ${heading}.`,
      ...changed.map((comparison) => line(comparison, most)),
      ...(same.length
        ? [`The same in both: ${same.map(({ collection, after }) => `${collection} (${after === null ? "a view" : documents(after)})`).join(", ")}.`]
        : []),
      `Every id: ${shownRoot}/${to.stamp}/diffs/${from.stamp}.json`,
      ...(note ? [note] : []),
    ].join("\n"),
  );
}
