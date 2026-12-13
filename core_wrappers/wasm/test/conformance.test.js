// Runs the engine's conformance cases. The format is described in
// book/src/reference/conformance.md.

import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { load } from "comb-wasm";
import { casesDirectory } from "./support.js";

const comb = await load();

const files = readdirSync(casesDirectory).filter((file) => file.endsWith(".json")).sort();
assert.notEqual(files.length, 0, "no cases found");

// JavaScript would round the nanosecond times, and a config must reach the
// engine unchanged. So large integers travel as marked strings.
const marked = (json) => json.replace(/(: *)(\d{16,})(?=\s*[,}\]])/g, '$1"integer:$2"');
const unmarked = (json) => json.replace(/"integer:(\d+)"/g, "$1");

let skipped = 0;
for (const file of files) {
  const text = readFileSync(join(casesDirectory, file), "utf8").replaceAll("{{comb_version}}", comb.version());
  const { name, steps } = JSON.parse(text);
  const config = unmarked(JSON.stringify(JSON.parse(marked(text)).config));

  // There is no disk here. Every case uses the memory backend so far.
  const skip = JSON.parse(config).backend !== "memory" && "needs the disk backend";
  if (skip) skipped++;

  test(`${file}: ${name}`, { skip }, () => {
    const store = comb.open(config);
    try {
      steps.forEach(({ request, response: expected }, index) => {
        const response = store.handle(JSON.stringify(request));
        const actual = response === null ? null : JSON.parse(response);
        fillPlaceholders(expected, actual);
        assert.deepEqual(actual, expected, `step ${index + 1}`);
      });
    } finally {
      store.close();
    }
  });
}

console.log(`conformance: ${files.length} cases, ${skipped} skipped because they need a disk`);

/** Replaces, in `actual`, what the placeholders in `expected` stand for. */
function fillPlaceholders(expected, actual) {
  if (typeof expected !== "object" || expected === null) return;
  if (typeof actual !== "object" || actual === null) return;
  // First, while `actual` is as the engine sent it.
  if (expected.structuredContent && actual.structuredContent) {
    const block = actual.content[0];
    assert.deepEqual(JSON.parse(block.text), actual.structuredContent);
    block.text = "{{structured}}";
  }
  for (const [key, want] of Object.entries(expected)) {
    if (want === "{{since}}" && typeof actual[key] === "string") actual[key] = want;
    else fillPlaceholders(want, actual[key]);
  }
}
