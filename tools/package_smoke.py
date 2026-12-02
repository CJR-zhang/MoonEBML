"""Build and exercise the distribution in an independent Wasm workspace."""

import re
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
CONSUMER = r'''
fn run() -> Unit raise @ebml.EbmlError {
  let source = #| <EBMLSchema xmlns="urn:ietf:rfc:8794" docType="pack-test" version="1"><element name="Record" id="0x1E8AC421" path="\Record" type="master" minOccurs="1" maxOccurs="1"/><element name="Count" id="0x82" path="\Record\Count" type="uinteger" range="1-10" minOccurs="1" maxOccurs="1"/></EBMLSchema>
  let profile = @schema.import_schema(source).profile
  let root = profile.schema.root().id
  let count = @ebml.id(0x82U)
  let data = @ebml.encode_document(
    @ebml.DocumentDraft::new(profile.doc_type),
    profile,
    [@ebml.ElementDraft::master(root, [@ebml.ElementDraft::leaf(count, b"\x03")], checksum=true)],
  )
  let index = @ebml.Index::build(@ebml.Source::from_bytes(data), [profile])
  let cell = index.find_path(0, [root, count][:])[0]
  guard index.read_value(cell) is @ebml.UnsignedValue(3UL) else { abort("unexpected value") }
  guard index.verify().checked_checksums == 1 else { abort("CRC verification did not run") }
}

fn main {
  run() catch { error => abort(@debug.to_string(error)) }
  println("Unpacked archive consumer passed on Wasm")
}
'''


def run(*args, cwd):
    subprocess.run(["moon", *args], cwd=cwd, check=True)


def field(manifest, key):
    return re.search(rf'^{key} = "([^"]+)"', manifest, re.MULTILINE).group(1)


def main():
    scratch_root = ROOT / "work"
    if scratch_root.resolve().parent != ROOT:
        raise ValueError("Scratch directory must remain inside MoonEBML")
    scratch_root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="package-smoke-", dir=scratch_root) as scratch:
        workspace = Path(scratch)
        build = workspace / "pack-build"
        run("package", "--frozen", "--target-dir", str(build), cwd=ROOT)
        archives = list((build / "publish").glob("*.zip"))
        if len(archives) != 1:
            raise ValueError(f"Expected one distribution archive, found {len(archives)}")

        library = workspace / "library"
        with ZipFile(archives[0]) as archive:
            members = {item.filename for item in archive.infolist() if not item.is_dir()}
            required = {"LICENSE", "README.md", "moon.mod", "moon.pkg",
                        "schema_xml/moon.pkg", "THIRD_PARTY.md"}
            if required - members:
                raise ValueError(f"Missing distribution files: {required - members}")
            forbidden = {"work", "out", "_build", ".git", ".mooncakes"}
            for name in members:
                member = Path(name)
                if member.is_absolute() or ".." in member.parts or forbidden.intersection(member.parts):
                    raise ValueError(f"Unexpected distribution path: {name}")
            archive.extractall(library)
        print(f"Verified {archives[0].name}: {len(members)} files", flush=True)

        manifest = (library / "moon.mod").read_text(encoding="utf-8")
        name, version = field(manifest, "name"), field(manifest, "version")
        consumer = workspace / "consumer"
        consumer.mkdir()
        (workspace / "moon.work").write_text('members = ["library", "consumer"]\n', encoding="utf-8")
        (consumer / "moon.mod").write_text(
            f'name = "local-test/moonebml-consumer"\npreferred_target = "wasm"\n'
            f'import {{\n  "{name}@{version}",\n}}\n',
            encoding="utf-8",
        )
        (consumer / "moon.pkg").write_text(
            f'import {{\n  "{name}" @ebml,\n  "{name}/schema_xml" @schema,\n'
            '  "moonbitlang/core/debug",\n}\npkgtype(kind: "executable")\n',
            encoding="utf-8",
        )
        (consumer / "main.mbt").write_text(CONSUMER, encoding="utf-8")
        run("run", ".", "--target", "wasm", "--deny-warn", cwd=consumer)


if __name__ == "__main__":
    main()
