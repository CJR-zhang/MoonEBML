///|
#external
type FileHost

///|
extern "js" fn range_read(
  host : FileHost,
  offset : String,
  count : Int32,
) -> Bytes =
  #| (host, at, count) => host.read(at, count)

///|
extern "js" fn range_write(
  host : FileHost,
  offset : String,
  bytes : Bytes,
) -> Unit =
  #| (host, at, bytes) => host.write(at, bytes)

///|
extern "js" fn throw_error(detail : String) -> Unit =
  #| (detail) => { throw new Error(detail); }

///|
fn from_host(
  host : FileHost,
  length : String,
) -> @ebml.Source raise @ebml.EbmlError {
  let length = @string.parse_uint64(length[:]) catch {
    _ => raise @ebml.Invalid(0UL, "host file length is outside UInt64")
  }
  @ebml.Source::new(length, (at, n) => range_read(host, at.to_string(), n))
}

///|
fn summary(
  source : @ebml.Source,
  check : Bool,
  max_entries : Int32,
) -> String raise @ebml.EbmlError {
  let index = @ebml.Index::build(source, @ebml.media_profiles())
  let documents : Array[Json] = []
  for i in 0..<index.document_count() {
    let doc = index.document(i).unwrap()
    documents.push({
      "type": doc.header.doc_type,
      "version": doc.header.doc_version.to_string(),
      "offset": doc.header.element.offset.to_string(),
      "end": doc.end.to_string(),
      "codecCount": index
      .find_path(
        i,
        [
          @ebml.id(0x18538067U),
          @ebml.id(0x1654ae6bU),
          @ebml.id(0xaeU),
          @ebml.id(0x86U),
        ][:],
      )
      .length(),
    })
  }
  let sections : Array[Json] = []
  for i in 0..<max_entries.max(0).min(index.element_count()) {
    let entry = index.entry(i).unwrap()
    let name = entry.rule
      .map(rule => rule.name)
      .unwrap_or(
        if entry.element.id == @ebml.void_id {
          "Void"
        } else if entry.element.id == @ebml.crc_id {
          "CRC-32"
        } else {
          "opaque"
        },
      )
    sections.push({
      "name": name,
      "offset": entry.element.offset.to_string(),
      "dataOffset": entry.element.payload_offset.to_string(),
      "end": entry.end.to_string(),
      "parent": match entry.parent {
        Some(parent) => Json(parent)
        None => Json::null()
      },
    })
  }
  let verification : Json = if check {
    let report = index.verify()
    {
      "checksums": report.checked_checksums,
      "checksumBytes": report.checksum_bytes.to_string(),
      "typedValues": report.checked_values,
    }
  } else {
    Json::null()
  }
  let result : Json = {
    "length": source.length().to_string(),
    "documents": documents,
    "elementCount": index.element_count(),
    "elements": sections,
    "verification": verification,
  }
  result.stringify()
}

///|
pub fn inspect_file(
  host : FileHost,
  length : String,
  check : Bool,
  max_entries : Int32,
) -> String {
  summary(from_host(host, length), check, max_entries) catch {
    error => {
      throw_error(@debug.to_string(error))
      ""
    }
  }
}

///|
fn rename_title(
  host : FileHost,
  length : String,
  title : String,
) -> String raise @ebml.EbmlError {
  let source = from_host(host, length)
  let profiles = @ebml.media_profiles()
  let index = @ebml.Index::build(source, profiles)
  let path = [@ebml.id(0x18538067U), @ebml.id(0x1549a966U), @ebml.id(0x7ba9U)]
  let names = index.find_path(0, path[:])
  if index.document_count() != 1 || names.length() != 1 {
    raise @ebml.Invalid(
      0UL, "a single-document input with exactly one Title is required",
    )
  }
  let plan = index.plan_checked_edit(names[0], @ebml.encode_utf8(title))
  let ranges = plan.writes()
  let edited = ranges[0]
  plan.apply(source, writes => {
    for span in writes {
      range_write(host, span.offset.to_string(), span.replacement)
    }
  })
  let updated = @ebml.Index::build(source, profiles)
  let revised = updated.find_path(0, path[:])
  guard revised.length() == 1 &&
    updated.read_value(revised[0]) is @ebml.Utf8Value(actual) &&
    actual == title else {
    raise @ebml.Invalid(
      edited.offset,
      "updated document did not decode to the requested title",
    )
  }
  let write_descriptions : Array[Json] = ranges.map(span => {
    let output : Json = {
      "offset": span.offset.to_string(),
      "end": (span.offset + span.replacement.length().to_uint64()).to_string(),
    }
    output
  })
  let result : Json = {
    "offset": edited.offset.to_string(),
    "end": (edited.offset + edited.replacement.length().to_uint64()).to_string(),
    "title": title,
    "updatedChecksums": ranges.length() - 1,
    "writes": write_descriptions,
  }
  result.stringify()
}

///|
pub fn replace_title(
  host : FileHost,
  length : String,
  title : String,
) -> String {
  rename_title(host, length, title) catch {
    error => {
      throw_error(@debug.to_string(error))
      ""
    }
  }
}
