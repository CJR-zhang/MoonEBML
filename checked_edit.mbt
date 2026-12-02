///|
pub(all) struct SpanWrite {
  offset : UInt64
  expected : Bytes
  replacement : Bytes
}

///|
priv struct ChecksumScope {
  field : ElementHeader
  end : UInt64
  original : UInt32
  updated : UInt32
}

///|
pub struct CheckedEdit {
  priv region : EditPlan
  priv writes : Array[SpanWrite]
  priv scopes : Array[ChecksumScope]
  priv block_bytes : Int32
}

///|
fn ChecksumScope::digest(
  self : ChecksumScope,
  source : Source,
  block_bytes : Int32,
) -> UInt32 raise EbmlError {
  let actual = source.element_at(
    self.field.offset,
    bound=self.end,
    max_size=max_vint_width,
  )
  if actual != self.field {
    raise Invalid(
      self.field.offset,
      "CRC field no longer matches the indexed scope",
    )
  }
  let start = known_end(self.field)
  crc32_source(source, start, self.end - start, block_bytes~)
}

///|
fn overlay_source(base : Source, writes : Array[SpanWrite]) -> Source {
  Source::new(base.length(), (offset, count) => {
    let bytes = base.read_exact(offset, count)
    let end = offset + count.to_uint64()
    let overlaps = writes.filter(write => {
      write.offset < end &&
      write.offset + write.replacement.length().to_uint64() > offset
    })
    if overlaps.is_empty() {
      return bytes
    }
    let merged = FixedArray::makei(count, i => bytes[i])
    for write in overlaps {
      let from = if offset > write.offset { offset } else { write.offset }
      let tail = write.offset + write.replacement.length().to_uint64()
      let stop = if end < tail { end } else { tail }
      let n = (stop - from).to_int()
      let buffer_at = (from - offset).to_int()
      let write_at = (from - write.offset).to_int()
      for i in 0..<n {
        merged[buffer_at + i] = write.replacement[write_at + i]
      }
    }
    Bytes::makei(count, i => merged[i])
  })
}

///|
fn checksum_bytes(value : UInt32) -> Bytes {
  Bytes::makei(4, i => (value >> (i * 8)).to_byte())
}

///|
/// Plan a positional edit and propagate CRC-32 substitutions from the
/// innermost checked master to the outermost. Existing CRCs must be sound.
pub fn Index::plan_checked_edit(
  self : Index,
  index : Int32,
  replacement : Bytes,
  max_region_bytes~ : Int32 = 16 * 1024 * 1024,
  max_checksum_bytes~ : UInt64 = 4UL * 1024UL * 1024UL * 1024UL,
  block_bytes~ : Int32 = 64 * 1024,
) -> CheckedEdit raise EbmlError {
  if block_bytes <= 0 || block_bytes > 16 * 1024 * 1024 {
    raise Limit(0UL, "invalid edit checksum block budget")
  }
  let region = self.plan_region(index, replacement, max_region_bytes, true)
  let writes : Array[SpanWrite] = [
    {
      offset: region.offset(),
      expected: region.expected(),
      replacement: region.replacement(),
    },
  ]
  let scopes : Array[ChecksumScope] = []
  let mut remaining = max_checksum_bytes
  for ancestor in self.ancestors(index).rev() {
    let owner = self.entries[ancestor]
    guard owner.checksum is Some(field) else { continue }
    let start = known_end(field)
    let coverage = owner.end - start
    if coverage > remaining {
      raise Limit(start, "enclosing CRC coverage exceeds edit checksum budget")
    }
    remaining -= coverage
    let current = self.source.read_exact(field.payload_offset, 4)
    let expected = decode_crc32(current[:], offset=field.payload_offset)
    let scope : ChecksumScope = {
      field,
      end: owner.end,
      original: expected,
      updated: expected,
    }
    if scope.digest(self.source, block_bytes) != expected {
      raise Invalid(field.payload_offset, "existing CRC-32 mismatch")
    }
    let updated = scope.digest(overlay_source(self.source, writes), block_bytes)
    scopes.push({ ..scope, updated, })
    writes.push({
      offset: field.payload_offset,
      expected: current,
      replacement: checksum_bytes(updated),
    })
  }
  { region, writes, scopes, block_bytes, }
}

///|
pub fn CheckedEdit::writes(self : CheckedEdit) -> Array[SpanWrite] {
  self.writes.copy()
}

///|
pub fn CheckedEdit::verify_before(
  self : CheckedEdit,
  source : Source,
) -> Unit raise EbmlError {
  self.region.verify_before(source)
  for scope in self.scopes {
    let position = scope.field.payload_offset
    let current = decode_crc32(
      source.read_exact(position, 4)[:],
      offset=position,
    )
    if current != scope.original ||
      scope.digest(source, self.block_bytes) != scope.original {
      raise Invalid(position, "checksum scope changed after edit planning")
    }
  }
}

///|
pub fn CheckedEdit::verify_after(
  self : CheckedEdit,
  source : Source,
) -> Unit raise EbmlError {
  self.region.verify_after(source)
  for scope in self.scopes {
    let position = scope.field.payload_offset
    let current = decode_crc32(
      source.read_exact(position, 4)[:],
      offset=position,
    )
    if current != scope.updated ||
      scope.digest(source, self.block_bytes) != scope.updated {
      raise Invalid(position, "written checksum scope failed verification")
    }
  }
}

///|
/// Call the host once with all disjoint writes. Operate on an unpublished
/// copy or check out an exclusive transactional object before calling this.
pub fn CheckedEdit::apply(
  self : CheckedEdit,
  source : Source,
  write : (Array[SpanWrite]) -> Unit raise EbmlError,
) -> Unit raise EbmlError {
  self.verify_before(source)
  let mutations = self.writes.filter(item => item.expected != item.replacement)
  if !mutations.is_empty() {
    write(mutations)
  }
  self.verify_after(source)
}
