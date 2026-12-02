import {
  closeSync, constants, copyFileSync, fstatSync, fsyncSync, linkSync,
  openSync, readSync, rmSync, writeSync,
} from "node:fs";
import { randomUUID } from "node:crypto";
import { basename, dirname, join } from "node:path";
import { inspect_file, replace_title } from "../_build/js/release/build/cmd/node/node.js";

function withinFile(path, flags, use) {
  const fd = openSync(path, flags);
  try {
    const size = fstatSync(fd, { bigint: true }).size;
    const host = {
      read(offset, count) {
        const position = BigInt(offset);
        const output = new Uint8Array(count);
        let consumed = 0;
        while (consumed < count) {
          const n = readSync(fd, output, consumed, count - consumed, position + BigInt(consumed));
          if (n === 0) throw new Error("File ended during a range read");
          consumed += n;
        }
        return output;
      },
      write(offset, data) {
        const position = Number(offset);
        if (!Number.isSafeInteger(position) || !Number.isSafeInteger(position + data.length)) {
          throw new Error("Edited range exceeds the Node write adapter's safe position");
        }
        let consumed = 0;
        while (consumed < data.length) {
          const n = writeSync(fd, data, consumed, data.length - consumed, position + consumed);
          if (n === 0) throw new Error("File write made no progress");
          consumed += n;
        }
      },
    };
    const result = use(host, size.toString());
    if (flags === "r+") fsyncSync(fd);
    return result;
  } finally {
    closeSync(fd);
  }
}

function editCopy(input, output, title) {
  const temporary = join(dirname(output), "." + basename(output) + "." + randomUUID() + ".tmp");
  try {
    copyFileSync(input, temporary, constants.COPYFILE_EXCL);
    const result = withinFile(temporary, "r+", (host, size) => replace_title(host, size, title));
    linkSync(temporary, output);
    return result;
  } finally {
    rmSync(temporary, { force: true });
  }
}

const [command, input, output, title, ...extra] = process.argv.slice(2);
try {
  let result;
  if ((command === "inspect" || command === "verify") && input && output === undefined) {
    result = withinFile(input, "r", (host, size) => inspect_file(host, size, command === "verify", 200));
  } else if (command === "retitle" && input && output && title !== undefined && extra.length === 0) {
    result = editCopy(input, output, title);
  } else {
    throw new Error("Usage: moonebml.mjs inspect|verify FILE  or  moonebml.mjs retitle INPUT NEW_OUTPUT TITLE");
  }
  console.log(JSON.stringify(JSON.parse(result), null, 2));
} catch (error) {
  console.error(error.message ?? String(error));
  process.exitCode = 1;
}
