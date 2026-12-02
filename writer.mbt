///|
pub(all) struct MasterDraft {
  children : Array[ElementDraft]
  unknown_size : Bool
  checksum : Bool
}

///|
pub(all) enum ElementBody {
  Leaf(Bytes)
  Children(MasterDraft)
}

///|
/// A wire-level draft. The caller supplies the document schema and payloads.
pub(all) struct ElementDraft {
  id : Bytes
  body : ElementBody
  size_width : Int32
}

///|
pub fn ElementDraft::leaf(
  id : Bytes,
  payload : Bytes,
  size_width~ : Int32 = 0,
) -> ElementDraft {
  { id, body: Leaf(payload), size_width, }
}

///|
pub fn ElementDraft::master(
  id : Bytes,
  children : Array[ElementDraft],
  unknown_size~ : Bool = false,
  checksum~ : Bool = false,
  size_width~ : Int32 = 0,
) -> ElementDraft {
  { id, body: Children({ children, unknown_size, checksum, }), size_width, }
}

///|
pub(all) struct WriteLimits {
  max_bytes : Int32
  max_depth : Int32
  max_elements : Int32
}

///|
pub fn WriteLimits::default() -> WriteLimits {
  { max_bytes: 64 * 1024 * 1024, max_depth: 64, max_elements: 1000000, }
}

///|
fn WriteLimits::validate(self : WriteLimits) -> Unit raise EbmlError {
  guard self.max_bytes >= 0 &&
    self.max_depth >= 1 &&
    self.max_depth <= 256 &&
    self.max_elements >= 0 else {
    raise Limit(0UL, "invalid element write limits")
  }
}

///|
priv enum PreparedBody {
  Data(Bytes)
  Items(Array[PreparedElement], Bool)
}

///|
priv struct PreparedElement {
  id : Bytes
  size : Bytes
  body : PreparedBody
  length : Int32
}

///|
priv struct PrepareState {
  limits : WriteLimits
  mut remaining : Int32
}

///|
fn checked_write_length(
  left : Int32,
  right : Int32,
  limit : Int32,
) -> Int32 raise EbmlError {
  guard left <= limit && right <= limit - left else {
    raise Limit(0UL, "encoded element exceeds the write byte limit")
  }
  left + right
}

///|
fn PrepareState::spend(self : PrepareState) -> Unit raise EbmlError {
  guard self.remaining > 0 else {
    raise Limit(0UL, "element write count exceeded")
  }
  self.remaining -= 1
}

///|
fn PrepareState::prepare(
  self : PrepareState,
  input : ElementDraft,
  depth : Int32,
) -> PreparedElement raise EbmlError {
  guard depth <= self.limits.max_depth else {
    raise Limit(0UL, "element write depth exceeded")
  }
  self.spend()
  let (_, id_end) = decode_id(input.id, max_width=input.id.length())
  guard id_end == input.id.length() else {
    raise Invalid(0UL, "element ID has trailing octets")
  }
  guard input.id != crc_id else {
    raise Invalid(0UL, "generate a CRC-32 through the enclosing Master draft")
  }
  let (body, data_length, unknown_size) = match input.body {
    Leaf(payload) => (Data(payload), payload.length(), false)
    Children(master) => {
      guard input.id != void_id else {
        raise Invalid(0UL, "Void is a binary element")
      }
      guard input.id != ebml_id || !master.unknown_size else {
        raise Invalid(0UL, "the EBML Header requires a known size")
      }
      let children = []
      let mut length = if master.checksum {
        self.spend()
        6
      } else {
        0
      }
      for child in master.children {
        let child = self.prepare(child, depth + 1)
        length = checked_write_length(
          length,
          child.length,
          self.limits.max_bytes,
        )
        children.push(child)
      }
      (Items(children, master.checksum), length, master.unknown_size)
    }
  }
  let value = if unknown_size {
    Unknown
  } else {
    Known(data_length.to_uint64())
  }
  let size = encode_size(value, width=input.size_width)
  let length = checked_write_length(
    input.id.length() + size.length(),
    data_length,
    self.limits.max_bytes,
  )
  { id: input.id, size, body, length, }
}

///|
fn place_bytes(out : FixedArray[Byte], at : Int32, data : Bytes) -> Int32 {
  for i in 0..<data.length() {
    out[at + i] = data[i]
  }
  at + data.length()
}

///|
fn emit_element(
  out : FixedArray[Byte],
  at : Int32,
  element : PreparedElement,
) -> Int32 {
  let start = place_bytes(out, place_bytes(out, at, element.id), element.size)
  match element.body {
    Data(bytes) => place_bytes(out, start, bytes)
    Items(children, checksum) => {
      let data_start = start + (if checksum { 6 } else { 0 })
      let mut end = data_start
      for child in children {
        end = emit_element(out, end, child)
      }
      if checksum {
        let mut state = 0xffffffffU
        for i in data_start..<end {
          state = crc32_byte(state, out[i])
        }
        out[start] = b'\xbf'
        out[start + 1] = b'\x84'
        ignore(place_bytes(out, start + 2, encode_crc32(state ^ 0xffffffffU)))
      }
      end
    }
  }
}

///|
/// Encode consecutive element trees under a shared byte, depth and count limit.
pub fn encode_elements(
  elements : ArrayView[ElementDraft],
  limits~ : WriteLimits = WriteLimits::default(),
) -> Bytes raise EbmlError {
  limits.validate()
  let state : PrepareState = { limits, remaining: limits.max_elements, }
  let prepared = []
  let mut length = 0
  for element in elements {
    let next = state.prepare(element, 1)
    length = checked_write_length(length, next.length, limits.max_bytes)
    prepared.push(next)
  }
  let out = FixedArray::make(length, b'\x00')
  let mut offset = 0
  for element in prepared {
    offset = emit_element(out, offset, element)
  }
  Bytes::makei(length, i => out[i])
}

///|
pub fn encode_element(
  element : ElementDraft,
  limits~ : WriteLimits = WriteLimits::default(),
) -> Bytes raise EbmlError {
  encode_elements([element], limits~)
}
