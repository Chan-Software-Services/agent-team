// A line comment.
import { readFile } from "node:fs";

/**
 * A JSDoc comment
 * of four lines.
 */
export function port(name: string): number {
  const url = `https://${name}`; // A trailing comment.
  /* A block comment. */
  const pattern = /\/\/ not a comment/;
  return url.length + pattern.source.length + "/* not one either */".length;
}
