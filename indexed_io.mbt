///|
/// Stream any indexed payload, including unknown-size masters whose end was
/// resolved by the walker. The receiver owns any processing or buffering.
pub fn Index::visit_payload(
  self : Index,
  index : Int32,
  visit : (UInt64, Bytes) -> Unit raise EbmlError,
  block_bytes~ : Int32 = 64 * 1024,
) -> Unit raise EbmlError {
  let entry = self.require(index)
  if block_bytes <= 0 || block_bytes > 16 * 1024 * 1024 {
    raise Limit(entry.element.offset, "invalid payload block size")
  }
  let mut cursor = entry.element.payload_offset
  while cursor < entry.end {
    let left = entry.end - cursor
    let size = if left < block_bytes.to_uint64() {
      left.to_int()
    } else {
      block_bytes
    }
    visit(cursor, self.source.read_exact(cursor, size))
    cursor += size.to_uint64()
  }
}

///|
/// Find contiguous direct Void siblings from the verified tree. Accept only
/// a declared leaf; an opaque element might contain structure unknown to us.
fn Index::plan_region(
  self : Index,
  index : Int32,
  replacement : Bytes,
  max_region_bytes : Int32,
  allow_checksum : Bool,
) -> EditPlan raise EbmlError {
  let target = self.require(index)
  guard target.rule is Some(rule) && rule.kind != ElementKind::Master else {
    raise Unsupported(
      target.element.offset,
      "a declared leaf is required for editing",
    )
  }
  let schema = self.documents[target.document].schema
  schema.check_length(
    rule.id,
    replacement.length().to_uint64(),
    target.element.offset,
  )
  if rule.kind != ElementKind::Binary || schema.has_value_constraint(rule.id) {
    let value = decode_payload(rule.kind, rule.effective_payload(replacement)) catch {
      error => raise at_wire_offset(error, target.element.payload_offset)
    }
    schema.check_value(rule.id, value, target.element.payload_offset)
  }
  let siblings = match target.parent {
    Some(parent) => self.children[parent]
    None => self.documents[target.document].roots
  }
  // Direct sibling arrays are in increasing preorder index.
  let mut lo = 0
  let mut hi = siblings.length()
  while lo < hi {
    let middle = lo + (hi - lo) / 2
    if siblings[middle] <= index {
      lo = middle + 1
    } else {
      hi = middle
    }
  }
  let following : Array[ElementHeader] = []
  while lo < siblings.length() {
    let next = self.entries[siblings[lo]].element
    if next.id != void_id {
      break
    }
    following.push(next)
    lo += 1
  }
  let scopes : Array[EditScope] = self
    .ancestors(index)
    .map(fn(parent) {
      let owner = self.entries[parent]
      {
        payload_start: owner.element.payload_offset,
        payload_end: owner.end,
        has_crc32: owner.checksum is Some(_),
      }
    })
  let options : EditOptions = {
    max_size_width: self.documents[target.document].header.max_size_width,
    max_region_bytes,
  }
  build_leaf_edit(
    self.source,
    target.element,
    rule.kind,
    following[:],
    scopes[:],
    replacement,
    options,
    allow_checksum,
  )
}

///|
/// Plan a replacement for a leaf outside CRC-protected ranges.
pub fn Index::plan_edit(
  self : Index,
  index : Int32,
  replacement : Bytes,
  max_region_bytes~ : Int32 = 16 * 1024 * 1024,
) -> EditPlan raise EbmlError {
  self.plan_region(index, replacement, max_region_bytes, false)
}
