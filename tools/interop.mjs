import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

function run(binary, args, { raw = false } = {}) {
  const child = spawnSync(binary, args, { maxBuffer: 16 * 1024 * 1024 });
  if (child.error) throw child.error;
  if (child.status !== 0) {
    throw new Error(binary + " exited " + child.status + "\n" + child.stderr.toString());
  }
  return raw ? child.stdout : JSON.parse(child.stdout.toString());
}

const output = join(process.cwd(), "out");
mkdirSync(output, { recursive: true });
const root = mkdtempSync(join(output, "interop-"));
const source = join(root, "source.mkv");
const edited = join(root, "edited.mkv");
const live = join(root, "stream.webm");
const tone = [
  "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
  "sine=frequency=440:sample_rate=48000:duration=0.3", "-c:a", "libopus",
];
run("ffmpeg", [...tone, "-metadata", "title=independent-reference", "-f", "matroska", source], { raw: true });
writeFileSync(live, run("ffmpeg", [...tone, "-f", "webm", "pipe:1"], { raw: true }));
const invoke = (...args) => run(process.execPath, ["bin/moonebml.mjs", ...args]);
const probe = (path) => run("ffprobe", [
  "-v", "error", "-show_entries", "format_tags=title:stream=codec_name,channels,sample_rate",
  "-of", "json", path,
]);
const before = invoke("verify", source);
const liveResult = invoke("verify", live);
assert.equal(before.documents[0].type, "matroska");
assert.equal(liveResult.documents[0].type, "webm");
assert.equal(before.documents[0].codecCount, 1);
assert.equal(liveResult.documents[0].codecCount, 1);
assert.equal(probe(live).streams[0].codec_name, "opus");
assert.ok(before.verification.checksums >= 1);

const edit = invoke("retitle", source, edited, "moon");
const after = invoke("verify", edited);
const originalBytes = readFileSync(source);
const editedBytes = readFileSync(edited);
assert.equal(after.length, before.length);
assert.equal(probe(edited).format.tags.title, "moon");
assert.deepEqual(probe(edited).streams, probe(source).streams);
assert.equal(after.verification.checksums, before.verification.checksums);
assert.equal(edit.writes.length, edit.updatedChecksums + 1);
const allNames = ["Cluster", "Tracks", "Cues"];
for (const name of allNames) {
  assert.equal(after.elements.find(node => node.name === name)?.offset,
    before.elements.find(node => node.name === name)?.offset);
}
let different = 0;
for (let i = 0; i < originalBytes.length; i++) {
  if (originalBytes[i] !== editedBytes[i]) {
    assert.ok(edit.writes.some(span => Number(span.offset) <= i && i < Number(span.end)));
    different++;
  }
}
assert.ok(different > 0);
const evidence = {
  source: { elements: before.elementCount, crc: before.verification.checksums },
  streamedWebM: { elements: liveResult.elementCount, codec: "opus" },
  edited: { title: edit.title, updatedCRC: edit.updatedChecksums, modifiedBytes: different },
};
writeFileSync(join(root, "evidence.json"), JSON.stringify(evidence, null, 2) + "\n");
console.log(JSON.stringify(evidence));
console.log(root);
