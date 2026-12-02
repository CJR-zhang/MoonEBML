///|
pub(all) struct VerifyOptions {
  checksum_block_bytes : Int32
  max_checksum_bytes : UInt64
  max_scalar_bytes : Int32
  max_total_scalar_bytes : UInt64
  check_checksums : Bool
  check_values : Bool
} derive(Eq, Debug)

///|
pub fn VerifyOptions::default() -> VerifyOptions {
  {
    checksum_block_bytes: 64 * 1024,
    max_checksum_bytes: 16UL * 1024UL * 1024UL * 1024UL,
    max_scalar_bytes: 1024 * 1024,
    max_total_scalar_bytes: 64UL * 1024UL * 1024UL,
    check_checksums: true,
    check_values: true,
  }
}

///|
pub(all) struct VerifyReport {
  documents : Int32
  elements : Int32
  checked_checksums : Int32
  checksum_bytes : UInt64
  checked_values : Int32
  scalar_bytes : UInt64
} derive(Eq, Debug)

///|
priv struct Verification {
  source : Source
  options : VerifyOptions
  mut crc_count : Int32
  mut crc_bytes : UInt64
  mut scalar_count : Int32
  mut scalar_bytes : UInt64
}

///|
fn Verification::checksum(
  self : Verification,
  parent : ElementHeader,
  end : UInt64,
  checksum : ElementHeader,
) -> Unit raise EbmlError {
  header_checksum(checksum, parent)
  let start = known_end(checksum)
  let length = end - start
  if length > self.options.max_checksum_bytes - self.crc_bytes {
    raise Limit(start, "aggregate CRC input exceeds verification budget")
  }
  let expected = decode_crc32(
    self.source.read_exact(checksum.payload_offset, 4)[:],
    offset=checksum.payload_offset,
  )
  let actual = crc32_source(
    self.source,
    start,
    length,
    block_bytes=self.options.checksum_block_bytes,
  )
  if actual != expected {
    raise Invalid(checksum.payload_offset, "CRC-32 mismatch")
  }
  self.crc_count += 1
  self.crc_bytes += length
}

///|
fn Verification::envelope(
  self : Verification,
  header : ElementHeader,
) -> Unit raise EbmlError {
  let end = known_end(header)
  let mut cursor = header.payload_offset
  while cursor < end {
    let field = self.source.element_at(cursor, bound=end)
    cursor = known_end(field)
    if field.id == crc_id {
      self.checksum(header, end, field)
    }
    if field.id == b"\x42\x81" && header.id == ebml_id {
      self.envelope(field)
    }
  }
}

///|
fn Verification::scalar(
  self : Verification,
  entry : Entry,
  rule : Rule,
  schema : Schema,
) -> Unit raise EbmlError {
  let length = entry.end - entry.element.payload_offset
  if length > self.options.max_scalar_bytes.to_uint64() ||
    length > self.options.max_total_scalar_bytes - self.scalar_bytes {
    raise Limit(
      entry.element.payload_offset,
      "typed scalar exceeds verification budget",
    )
  }
  let raw = self.source.read_exact(
    entry.element.payload_offset,
    length.to_int(),
  )
  let value = decode_payload(rule.kind, rule.effective_payload(raw)) catch {
    error => raise at_wire_offset(error, entry.element.payload_offset)
  }
  schema.check_value(rule.id, value, entry.element.payload_offset)
  self.scalar_count += 1
  self.scalar_bytes += length
}

///|
/// Validate checksums and typed scalar payloads in the indexed document. An
/// opaque Binary element is never read solely for type checking. Bytes covered
/// by nested checksums count once for each checksum that covers them.
pub fn Index::verify(
  self : Index,
  options~ : VerifyOptions = VerifyOptions::default(),
) -> VerifyReport raise EbmlError {
  if options.checksum_block_bytes <= 0 ||
    options.checksum_block_bytes > 16 * 1024 * 1024 ||
    options.max_scalar_bytes < 0 {
    raise Limit(0UL, "invalid verification resource settings")
  }
  let checks : Verification = {
    source: self.source,
    options,
    crc_count: 0,
    crc_bytes: 0UL,
    scalar_count: 0,
    scalar_bytes: 0UL,
  }
  if options.check_checksums {
    for doc in self.documents {
      checks.envelope(doc.header.element)
    }
  }
  for entry in self.entries {
    if options.check_checksums && entry.checksum is Some(crc) {
      checks.checksum(entry.element, entry.end, crc)
    }
    let schema = self.documents[entry.document].schema
    if options.check_values &&
      entry.rule is Some(rule) &&
      rule.kind != ElementKind::Master &&
      (rule.kind != ElementKind::Binary || schema.has_value_constraint(rule.id)) {
      checks.scalar(entry, rule, schema)
    }
  }
  {
    documents: self.documents.length(),
    elements: self.entries.length(),
    checked_checksums: checks.crc_count,
    checksum_bytes: checks.crc_bytes,
    checked_values: checks.scalar_count,
    scalar_bytes: checks.scalar_bytes,
  }
}
