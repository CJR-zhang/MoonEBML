///|
priv enum StreamData {
  BytesPayload(Bytes)
  RangePayload(Source, UInt64, UInt64)
  StreamChildren(Array[StreamDraft], Bool, Bool)
}

///|
/// A declarative element with either an in-memory, borrowed, or nested payload.
pub struct StreamDraft {
  priv code : Bytes
  priv data : StreamData
  priv width : Int32
}

///|
pub fn StreamDraft::bytes(
  code : Bytes,
  data : Bytes,
  size_width~ : Int32 = 0,
) -> StreamDraft {
  { code, data: BytesPayload(data), width: size_width, }
}

///|
pub fn StreamDraft::range(
  code : Bytes,
  source : Source,
  offset : UInt64,
  length : UInt64,
  size_width~ : Int32 = 0,
) -> StreamDraft {
  { code, data: RangePayload(source, offset, length), width: size_width, }
}

///|
pub fn StreamDraft::master(
  code : Bytes,
  children : Array[StreamDraft],
  unknown_size~ : Bool = false,
  checksum~ : Bool = false,
  size_width~ : Int32 = 0,
) -> StreamDraft {
  {
    code,
    data: StreamChildren(children, unknown_size, checksum),
    width: size_width,
  }
}

///|
fn StreamDraft::from_element(element : ElementDraft) -> StreamDraft {
  match element.body {
    Leaf(data) =>
      StreamDraft::bytes(element.id, data, size_width=element.size_width)
    Children(master) =>
      StreamDraft::master(
        element.id,
        master.children.map(StreamDraft::from_element),
        unknown_size=master.unknown_size,
        checksum=master.checksum,
        size_width=element.size_width,
      )
  }
}

///|
pub fn Index::borrow_leaf(
  self : Index,
  index : Int32,
) -> StreamDraft raise EbmlError {
  let entry = self.require(index)
  if (entry.rule is Some(rule) && rule.kind == ElementKind::Master) ||
    entry.element.id == crc_id {
    raise Invalid(entry.element.offset, "borrowing requires a non-CRC leaf")
  }
  StreamDraft::range(
    entry.element.id,
    self.source,
    entry.element.payload_offset,
    entry.end - entry.element.payload_offset,
    size_width=entry.element.size_width,
  )
}

///|
pub(all) struct StreamLimits {
  max_depth : Int32
  max_elements : Int32
  max_output : UInt64
  max_checksum_bytes : UInt64
  block_bytes : Int32
}

///|
pub fn StreamLimits::default() -> StreamLimits {
  {
    max_depth: 128,
    max_elements: 1_000_000,
    max_output: 0xffffffffffffffffUL,
    max_checksum_bytes: 16UL * 1024UL * 1024UL * 1024UL,
    block_bytes: 64 * 1024,
  }
}

///|
priv enum Piece {
  Inline(Bytes)
  Borrowed(Source, UInt64, UInt64)
}

///|
fn Piece::size(self : Piece) -> UInt64 {
  match self {
    Inline(bytes) => bytes.length().to_uint64()
    Borrowed(_, _, len) => len
  }
}

///|
fn Piece::read(
  self : Piece,
  offset : UInt64,
  len : Int32,
) -> Bytes raise EbmlError {
  match self {
    Inline(bytes) => bytes[offset.to_int():offset.to_int() + len].to_owned()
    Borrowed(source, start, _) => source.read_exact(start + offset, len)
  }
}

///|
priv struct Scheduled {
  at : UInt64
  item : Piece
}

///|
pub struct StreamPlan {
  priv bytes : UInt64
  priv intervals : Array[Scheduled]
  priv block_bytes : Int32
}

///|
priv struct StreamBuilder {
  pieces : Array[Piece]
  limits : StreamLimits
  mut count : Int32
  mut checked : UInt64
}

///|
fn add_stream(a : UInt64, b : UInt64, cap : UInt64) -> UInt64 raise EbmlError {
  if a > cap || b > cap - a {
    raise Limit(0UL, "stream plan output limit or offset overflow")
  }
  a + b
}

///|
fn StreamBuilder::charge(self : StreamBuilder) -> Unit raise EbmlError {
  if self.count == self.limits.max_elements {
    raise Limit(0UL, "stream plan element limit exceeded")
  }
  self.count += 1
}

///|
fn piece_block(remain : UInt64, max : Int32) -> Int32 {
  if remain <= max.to_uint64() {
    remain.to_int()
  } else {
    max
  }
}

///|
fn StreamBuilder::digest(
  self : StreamBuilder,
  start : Int32,
  length : UInt64,
) -> UInt32 raise EbmlError {
  let cap = self.limits.max_checksum_bytes
  if length > cap - self.checked {
    raise Limit(0UL, "stream plan checksum budget exhausted")
  }
  self.checked += length
  let mut state = Crc32::new()
  for i in start..<self.pieces.length() {
    let piece = self.pieces[i]
    let end = piece.size()
    let mut at = 0UL
    while at < end {
      let n = piece_block(end - at, self.limits.block_bytes)
      state = state.update(piece.read(at, n)[:])
      at += n.to_uint64()
    }
  }
  state.value()
}

///|
fn StreamBuilder::add(
  self : StreamBuilder,
  draft : StreamDraft,
  depth : Int32,
) -> UInt64 raise EbmlError {
  if depth > self.limits.max_depth {
    raise Limit(0UL, "stream plan nesting limit exceeded")
  }
  self.charge()
  let (_, width) = decode_id(draft.code, max_width=draft.code.length())
  if width != draft.code.length() || draft.code == crc_id {
    raise Invalid(0UL, "invalid streamed element ID")
  }
  let frame = self.pieces.length()
  self.pieces.push(Inline(b""))
  let (length, size) = match draft.data {
    BytesPayload(bytes) => {
      if draft.code == ebml_id {
        raise Invalid(0UL, "EBML header is a master")
      }
      self.pieces.push(Inline(bytes))
      let len = bytes.length().to_uint64()
      (len, Known(len))
    }
    RangePayload(source, from, len) => {
      if draft.code == ebml_id ||
        from > source.length() ||
        len > source.length() - from {
        raise Invalid(from, "borrowed payload lies outside its source")
      }
      self.pieces.push(Borrowed(source, from, len))
      (len, Known(len))
    }
    StreamChildren(children, unknown, checksum) => {
      if draft.code == void_id || (draft.code == ebml_id && unknown) {
        raise Invalid(0UL, "invalid framing element in stream draft")
      }
      let piece = self.pieces.length()
      if checksum {
        self.charge()
        self.pieces.push(Inline(b""))
      }
      let mut payload = 0UL
      for child in children {
        payload = add_stream(
          payload,
          self.add(child, depth + 1),
          self.limits.max_output,
        )
      }
      if checksum {
        let digest = self.digest(piece + 1, payload)
        self.pieces[piece] = Inline(b"\xbf\x84" + checksum_bytes(digest))
        payload = add_stream(payload, 6UL, self.limits.max_output)
      }
      (payload, if unknown { Unknown } else { Known(payload) })
    }
  }
  let header = draft.code + encode_size(size, width=draft.width)
  self.pieces[frame] = Inline(header)
  add_stream(length, header.length().to_uint64(), self.limits.max_output)
}

///|
/// Plan a UInt64-addressable output, retaining ranges for large payloads.
/// Only checksum-protected ranges need to be read during planning.
pub fn plan_stream(
  drafts : Array[StreamDraft],
  limits~ : StreamLimits = StreamLimits::default(),
) -> StreamPlan raise EbmlError {
  if limits.max_depth <= 0 ||
    limits.max_depth > 256 ||
    limits.max_elements <= 0 ||
    limits.block_bytes <= 0 ||
    limits.block_bytes > 16 * 1024 * 1024 {
    raise Limit(0UL, "invalid stream planning bounds")
  }
  let builder : StreamBuilder = { pieces: [], limits, count: 0, checked: 0UL, }
  let mut total = 0UL
  for draft in drafts {
    total = add_stream(total, builder.add(draft, 1), limits.max_output)
  }
  let intervals : Array[Scheduled] = []
  let mut at = 0UL
  for item in builder.pieces {
    if item.size() != 0UL {
      intervals.push({ at, item, })
      at += item.size()
    }
  }
  if at != total {
    raise Invalid(at, "composed output does not match the planned length")
  }
  { bytes: total, intervals, block_bytes: limits.block_bytes, }
}

///|
pub fn StreamPlan::length(self : StreamPlan) -> UInt64 {
  self.bytes
}

///|
fn StreamPlan::locate(self : StreamPlan, byte : UInt64) -> Int32 {
  let mut lo = 0
  let mut hi = self.intervals.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if self.intervals[mid].at <= byte {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo - 1
}

///|
/// A virtual concatenated source supporting validation and random access
/// before any destination is written.
pub fn StreamPlan::view(self : StreamPlan) -> Source {
  Source::new(self.bytes, (offset, count) => {
    let start = self.locate(offset)
    let first = self.intervals[start]
    let inner = offset - first.at
    if count.to_uint64() <= first.item.size() - inner {
      return first.item.read(inner, count)
    }
    let assembled = FixedArray::make(count, b'\x00')
    let mut written = 0
    let mut block = start
    while written < count {
      let item = self.intervals[block]
      let lower = offset + written.to_uint64() - item.at
      let n = piece_block(item.item.size() - lower, count - written)
      let data = item.item.read(lower, n)
      for i in 0..<n {
        assembled[written + i] = data[i]
      }
      written += n
      block += 1
    }
    Bytes::makei(count, i => assembled[i])
  })
}

///|
/// Emit in strictly ascending order with counters in UInt64. The receiver can
/// abort by raising, and controls publication of the temporary output.
pub fn StreamPlan::emit(
  self : StreamPlan,
  append : (UInt64, Bytes) -> Unit raise EbmlError,
) -> Unit raise EbmlError {
  for part in self.intervals {
    let mut inside = 0UL
    while inside < part.item.size() {
      let n = piece_block(part.item.size() - inside, self.block_bytes)
      append(part.at + inside, part.item.read(inside, n))
      inside += n.to_uint64()
    }
  }
}

///|
pub fn plan_document(
  draft : DocumentDraft,
  profile : Profile,
  body : Array[StreamDraft],
  limits~ : StreamLimits = StreamLimits::default(),
) -> StreamPlan raise EbmlError {
  if draft.doc_type != profile.doc_type {
    raise Invalid(0UL, "stream draft DocType does not match its schema")
  }
  let elements = [StreamDraft::from_element(draft.envelope())]
  elements.append(body)
  let plan = plan_stream(elements, limits~)
  let options = {
    ..ScanOptions::default(),
    max_depth: limits.max_depth,
    max_elements: limits.max_elements,
    max_field_width: draft.max_id_width.max(draft.max_size_width).max(8),
    reject_unknown: true,
  }
  let index = Index::build(plan.view(), [profile], options~)
  if index.document_count() != 1 {
    raise Invalid(0UL, "stream draft must describe one independent document")
  }
  let options = {
    ..VerifyOptions::default(),
    max_checksum_bytes: limits.max_checksum_bytes,
    checksum_block_bytes: limits.block_bytes,
  }
  ignore(index.verify(options~))
  plan
}
