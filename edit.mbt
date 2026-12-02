///|
/// A resolved Master span from a validated index, ordered outermost first.
pub(all) struct EditScope {
  payload_start : UInt64
  payload_end : UInt64
  has_crc32 : Bool
}

///|
pub(all) struct EditOptions {
  max_size_width : Int32
  max_region_bytes : Int32
}

///|
pub fn EditOptions::default() -> EditOptions {
  { max_size_width: 8, max_region_bytes: 16 * 1024 * 1024, }
}

///|
pub struct EditPlan {
  priv position : UInt64
  priv original : Bytes
  priv updated : Bytes
  priv source_length : UInt64
  priv guards : Array[(UInt64, Byte)]
}

///|
pub fn EditPlan::offset(self : EditPlan) -> UInt64 {
  self.position
}

///|
pub fn EditPlan::end_offset(self : EditPlan) -> UInt64 {
  self.position + self.original.length().to_uint64()
}

///|
pub fn EditPlan::expected(self : EditPlan) -> Bytes {
  self.original
}

///|
pub fn EditPlan::replacement(self : EditPlan) -> Bytes {
  self.updated
}

///|
fn EditPlan::verify_extent(
  self : EditPlan,
  source : Source,
) -> Unit raise EbmlError {
  guard source.length() == self.source_length else {
    raise Invalid(self.position, "edit plan source length changed")
  }
}

///|
pub fn EditPlan::verify_before(
  self : EditPlan,
  source : Source,
) -> Unit raise EbmlError {
  self.verify_extent(source)
  for pair in self.guards {
    let (at, expected) = pair
    guard source.read_exact(at, 1)[0] == expected else {
      raise Invalid(at, "enclosing Master changed after edit planning")
    }
  }
  guard source.read_exact(self.position, self.original.length()) ==
    self.original else {
    raise Invalid(self.position, "edit region changed after planning")
  }
}

///|
pub fn EditPlan::verify_after(
  self : EditPlan,
  source : Source,
) -> Unit raise EbmlError {
  self.verify_extent(source)
  guard source.read_exact(self.position, self.updated.length()) == self.updated else {
    raise Invalid(self.position, "edited bytes did not match the plan")
  }
}

///|
/// The host must hold exclusive access for this operation and make the write
/// visible to the source before returning. The writer controls durability.
pub fn EditPlan::apply(
  self : EditPlan,
  source : Source,
  write : (UInt64, Bytes) -> Unit raise EbmlError,
) -> Unit raise EbmlError {
  self.verify_before(source)
  if self.original != self.updated {
    write(self.position, self.updated)
  }
  self.verify_after(source)
}

///|
fn checked_edit_end(
  source : Source,
  header : ElementHeader,
  bound : UInt64,
  max_size_width : Int32,
) -> UInt64 raise EbmlError {
  let actual = source.element_at(
    header.offset,
    bound~,
    max_id=max_vint_width,
    max_size=max_size_width,
  )
  guard actual == header else {
    raise Invalid(
      header.offset,
      "indexed element header does not match the source",
    )
  }
  guard actual.end_offset() is Some(end) else {
    raise Unsupported(
      header.offset,
      "in-place edits require a known-size leaf or Void",
    )
  }
  end
}

///|
fn edit_boundary(
  source : Source,
  ancestors : ArrayView[EditScope],
  target : ElementHeader,
  allow_checksum : Bool,
) -> (UInt64, Array[(UInt64, Byte)]) raise EbmlError {
  let mut bound = source.length()
  let mut previous_start : UInt64? = None
  let guards = []
  for ancestor in ancestors {
    guard ancestor.payload_start < ancestor.payload_end &&
      ancestor.payload_start <= target.offset &&
      target.offset < ancestor.payload_end &&
      ancestor.payload_end <= bound &&
      !(previous_start is Some(start) && ancestor.payload_start <= start) else {
      raise Invalid(
        target.offset,
        "edit scope does not enclose the indexed leaf",
      )
    }
    // The validated walk is authoritative for CRC presence. Reading the first
    // ordered child again catches changes to the RFC-defined CRC location.
    let first = source.read_exact(ancestor.payload_start, 1)[0]
    if (first == b'\xbf') != ancestor.has_crc32 {
      raise Invalid(
        ancestor.payload_start,
        "enclosing CRC position differs from index",
      )
    }
    if ancestor.has_crc32 && !allow_checksum {
      raise Unsupported(
        target.offset,
        "in-place edit would require rewriting an enclosing CRC-32",
      )
    }
    guards.push((ancestor.payload_start, first))
    previous_start = Some(ancestor.payload_start)
    bound = ancestor.payload_end
  }
  (bound, guards)
}

///|
fn width_for_edit(
  length : Int32,
  available : Int32,
  shortest : Int32,
  max_width : Int32,
) -> Int32? {
  if length > available {
    return None
  }
  if available - length != 1 {
    Some(shortest)
  } else if shortest < max_width {
    // Widen the data size VINT to consume a remainder too short for Void.
    Some(shortest + 1)
  } else {
    None
  }
}

///|
fn void_piece(
  remaining : Int32,
  max_width : Int32,
) -> (Int32, Bytes) raise EbmlError {
  let mut total = remaining
  if max_width < 5 {
    let ceiling = (1 << (7 * max_width)) - 1 + max_width
    if total > ceiling {
      // When splitting a very narrow size field, leave at least two octets
      // for the next Void.
      total = if total == ceiling + 1 { ceiling - 1 } else { ceiling }
    }
  }
  let mut width = 1
  while width <= max_width && total > width {
    let payload = (total - width - 1).to_uint64()
    if known_size_fits(payload, width) {
      return (total, encode_size(Known(payload), width~))
    }
    width += 1
  }
  raise Invalid(0UL, "available padding cannot be encoded as Void")
}

///|
fn edited_bytes(
  target : ElementHeader,
  payload : Bytes,
  width : Int32,
  region : Int32,
  max_width : Int32,
) -> Bytes raise EbmlError {
  let size = encode_size(Known(payload.length().to_uint64()), width~)
  let bytes = FixedArray::make(region, b'\x00')
  let data_at = place_bytes(bytes, place_bytes(bytes, 0, target.id), size)
  let mut at = place_bytes(bytes, data_at, payload)
  while at < region {
    let (length, field) = void_piece(region - at, max_width)
    bytes[at] = b'\xec'
    ignore(place_bytes(bytes, at + 1, field))
    at += length
  }
  Bytes::makei(region, i => bytes[i])
}

///|
/// Replace a known-size leaf and absorb only contiguous following Void
/// siblings needed for the edit. Remaining space becomes valid Void and the
/// bytes beyond the selected region keep their offsets. Supply all enclosing
/// Master spans from a validated index and maintain exclusive source access.
fn build_leaf_edit(
  source : Source,
  target : ElementHeader,
  kind : ElementKind,
  following_voids : ArrayView[ElementHeader],
  ancestors : ArrayView[EditScope],
  replacement : Bytes,
  options : EditOptions,
  allow_checksum : Bool,
) -> EditPlan raise EbmlError {
  guard options.max_region_bytes > 0 &&
    options.max_size_width > 0 &&
    options.max_size_width <= max_vint_width else {
    raise Limit(target.offset, "invalid in-place edit limits")
  }
  guard kind != Master &&
    target.id != crc_id &&
    target.id != void_id &&
    target.id != ebml_id else {
    raise Unsupported(target.offset, "in-place edit requires a non-global leaf")
  }
  validate_payload(kind, replacement) catch {
    error => raise at_wire_offset(error, target.payload_offset)
  }
  let (bound, guards) = edit_boundary(source, ancestors, target, allow_checksum)
  let mut end = checked_edit_end(source, target, bound, options.max_size_width)
  let shortest = encode_size(Known(replacement.length().to_uint64())).length()
  guard shortest <= options.max_size_width else {
    raise Limit(
      target.offset,
      "replacement length exceeds the data size width limit",
    )
  }
  let framing = target.id_width + shortest
  guard framing <= options.max_region_bytes &&
    replacement.length() <= options.max_region_bytes - framing else {
    raise Limit(target.offset, "replacement exceeds the edit byte limit")
  }
  let required = framing + replacement.length()
  let mut selected : Int32? = None
  for i in 0..<=following_voids.length() {
    let extent = end - target.offset
    guard extent <= options.max_region_bytes.to_uint64() else {
      raise Limit(target.offset, "edit region exceeds the edit byte limit")
    }
    selected = width_for_edit(
      required,
      extent.to_int(),
      shortest,
      options.max_size_width,
    )
    if selected is Some(_) {
      break
    }
    if i < following_voids.length() {
      let next = following_voids[i]
      guard next.id == void_id && next.offset == end else {
        raise Invalid(
          next.offset,
          "edit reserve must be contiguous following Void siblings",
        )
      }
      end = checked_edit_end(source, next, bound, options.max_size_width)
    }
  }
  guard selected is Some(width) else {
    raise Limit(
      target.offset,
      "replacement does not fit the leaf and following Void reserve",
    )
  }
  let length = (end - target.offset).to_int()
  {
    position: target.offset,
    original: source.read_exact(target.offset, length),
    updated: edited_bytes(
      target,
      replacement,
      width,
      length,
      options.max_size_width,
    ),
    source_length: source.length(),
    guards,
  }
}

///|
pub fn plan_leaf_edit(
  source : Source,
  target : ElementHeader,
  kind : ElementKind,
  following_voids : ArrayView[ElementHeader],
  ancestors : ArrayView[EditScope],
  replacement : Bytes,
  options~ : EditOptions = EditOptions::default(),
) -> EditPlan raise EbmlError {
  build_leaf_edit(
    source, target, kind, following_voids, ancestors, replacement, options, false,
  )
}
