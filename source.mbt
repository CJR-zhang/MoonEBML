///|
/// A fixed-length logical byte source. The host must keep its contents stable
/// for the lifetime of a scan or edit plan.
pub struct Source {
  length : UInt64
  priv reader : (UInt64, Int32) -> Bytes raise EbmlError
}

///|
pub fn Source::new(
  length : UInt64,
  reader : (UInt64, Int32) -> Bytes raise EbmlError,
) -> Source {
  { length, reader, }
}

///|
pub fn Source::from_bytes(data : Bytes) -> Source {
  Source::new(data.length().to_uint64(), (offset, count) => {
    let start = offset.to_int()
    data[start:start + count].to_owned()
  })
}

///|
pub fn Source::length(self : Source) -> UInt64 {
  self.length
}

///|
pub fn Source::read_exact(
  self : Source,
  offset : UInt64,
  count : Int32,
) -> Bytes raise EbmlError {
  if count < 0 {
    raise Invalid(offset, "negative read length")
  }
  if offset > self.length || count.to_uint64() > self.length - offset {
    raise Truncated(offset, count)
  }
  if count == 0 {
    return b""
  }
  let bytes = (self.reader)(offset, count)
  if bytes.length() != count {
    raise Truncated(offset, count)
  }
  bytes
}

///|
pub(all) struct ElementHeader {
  id : Bytes
  offset : UInt64
  payload_offset : UInt64
  size : Size
  id_width : Int32
  size_width : Int32
} derive(Eq, Debug)

///|
pub fn ElementHeader::end_offset(self : ElementHeader) -> UInt64? {
  match self.size {
    Known(length) =>
      if length <= 0xffffffffffffffffUL - self.payload_offset {
        Some(self.payload_offset + length)
      } else {
        None
      }
    Unknown => None
  }
}

///|
pub fn ElementHeader::read_payload(
  self : ElementHeader,
  source : Source,
  max_bytes~ : Int32 = 1024 * 1024,
) -> Bytes raise EbmlError {
  match self.size {
    Known(count) => {
      if max_bytes < 0 || count > max_bytes.to_uint64() {
        raise Limit(self.payload_offset, "element payload exceeds read budget")
      }
      source.read_exact(self.payload_offset, count.to_int())
    }
    Unknown =>
      raise Invalid(self.offset, "unknown-size element needs a resolved range")
  }
}

///|
fn vint_field(
  source : Source,
  offset : UInt64,
  bound : UInt64,
  max_width : Int32,
) -> Bytes raise EbmlError {
  if max_width <= 0 || max_width > max_vint_width {
    raise Limit(offset, "invalid VINT width budget")
  }
  let mut zeros = 0
  while zeros < (max_width + 7) / 8 {
    let delta = zeros.to_uint64()
    if offset >= bound || delta >= bound - offset {
      raise Truncated(offset, zeros + 1)
    }
    let octet = source.read_exact(offset + delta, 1)[0].to_int()
    if octet != 0 {
      let mut marker = 0x80
      let mut width = zeros * 8 + 1
      while (octet & marker) == 0 {
        marker = marker >> 1
        width += 1
      }
      if width > max_width {
        raise Invalid(offset, "VINT wider than the declared limit")
      }
      if width.to_uint64() > bound - offset {
        raise Truncated(offset, width)
      }
      return if width == 1 {
        Bytes::make(1, octet.to_byte())
      } else {
        source.read_exact(offset, width)
      }
    }
    zeros += 1
  }
  raise Invalid(offset, "VINT marker missing within the declared limit")
}

///|
fn at_wire_offset(error : EbmlError, offset : UInt64) -> EbmlError {
  match error {
    Invalid(relative, message) => Invalid(offset + relative, message)
    Truncated(relative, count) => Truncated(offset + relative, count)
    Limit(relative, message) => Limit(offset + relative, message)
    Unsupported(relative, message) => Unsupported(offset + relative, message)
  }
}

///|
/// Read only framing bytes. Before exposing any finite element, verify that its
/// entire advertised extent fits the caller's enclosing boundary.
pub fn Source::element_at(
  self : Source,
  offset : UInt64,
  bound~ : UInt64 = self.length,
  max_id~ : Int32 = 4,
  max_size~ : Int32 = 8,
) -> ElementHeader raise EbmlError {
  if bound > self.length || offset > bound {
    raise Invalid(offset, "element boundary is outside the source")
  }
  let id_bytes = vint_field(self, offset, bound, max_id)
  let (element_id, id_width) = decode_id(id_bytes, max_width=max_id) catch {
    error => raise at_wire_offset(error, offset)
  }
  let size_at = offset + id_width.to_uint64()
  let size_bytes = vint_field(self, size_at, bound, max_size)
  let (size, size_width) = decode_size(size_bytes, max_width=max_size) catch {
    error => raise at_wire_offset(error, size_at)
  }
  let payload_offset = size_at + size_width.to_uint64()
  match size {
    Known(count) =>
      if count > bound - payload_offset {
        raise Invalid(offset, "element extends beyond its parent")
      }
    Unknown => ()
  }
  { id: element_id, offset, payload_offset, size, id_width, size_width, }
}
