///|
/// Maximum VINT width accepted by the bounded in-memory codec.
pub let max_vint_width : Int32 = 256

///|
priv struct VintMarker {
  width : Int32
  octet : Int32
  mask : Int32
}

///|
fn vint_marker(
  data : Bytes,
  offset : Int32,
  max_width : Int32,
) -> VintMarker raise EbmlError {
  let length = data.length()
  guard offset >= 0 && offset <= length else {
    raise Invalid(0UL, "VINT offset is outside the input")
  }
  let at = offset.to_uint64()
  guard max_width > 0 && max_width <= max_vint_width else {
    raise Limit(at, "VINT width budget must be within 1..256")
  }
  let head_length = (max_width + 7) / 8
  for index in 0..<head_length {
    guard index < length - offset else { raise Truncated(at, index + 1) }
    let byte = data[offset + index].to_int()
    if byte != 0 {
      let mut mask = 0x80
      let mut bit = 0
      while (byte & mask) == 0 {
        mask = mask >> 1
        bit += 1
      }
      let width = index * 8 + bit + 1
      guard width <= max_width else {
        raise Limit(at, "VINT exceeds its width budget")
      }
      guard width <= length - offset else { raise Truncated(at, width) }
      return { width, octet: index, mask, }
    }
  }
  raise Limit(at, "VINT marker is outside its width budget")
}

///|
fn marker_value(data : Bytes, offset : Int32, marker : VintMarker) -> Int32 {
  data[offset + marker.octet].to_int() & (marker.mask - 1)
}

///|
fn all_one_data(data : Bytes, offset : Int32, marker : VintMarker) -> Bool {
  if marker_value(data, offset, marker) != marker.mask - 1 {
    return false
  }
  for byte in data[offset + marker.octet + 1:offset + marker.width] {
    if byte != b'\xff' {
      return false
    }
  }
  true
}

///|
fn id_is_shortest(data : Bytes, offset : Int32, marker : VintMarker) -> Bool {
  if marker.width == 1 {
    return true
  }
  // The all-ones value of the preceding width is its first unrepresentable ID.
  let lower_bits = 7 * (marker.width - 1)
  let threshold_octet = marker.width - 1 - lower_bits / 8
  let leading_threshold = (1 << (lower_bits % 8)) - 1
  for index = marker.octet; index < marker.width; index = index + 1 {
    let octet = if index == marker.octet {
      marker_value(data, offset, marker)
    } else {
      data[offset + index].to_int()
    }
    let threshold = if index < threshold_octet {
      0
    } else if index == threshold_octet {
      leading_threshold
    } else {
      255
    }
    if octet != threshold {
      return octet > threshold
    }
  }
  true
}

///|
/// Spell a familiar numeric EBML ID in big-endian order. Validate a raw
/// spelling with decode_id when it originates outside the schema.
pub fn id(raw : UInt32) -> Bytes {
  let mut width = 1
  let mut remaining = raw
  while remaining > 0xffU {
    width += 1
    remaining = remaining >> 8
  }
  Bytes::makei(width, index => (raw >> ((width - 1 - index) * 8)).to_byte())
}

///|
/// Read one canonical element ID and return its original bytes and width.
/// The single-octet ID 0x80 is permitted by RFC 9559 section 4.2.
pub fn decode_id(
  data : Bytes,
  offset~ : Int32 = 0,
  max_width~ : Int32 = 4,
) -> (Bytes, Int32) raise EbmlError {
  let marker = vint_marker(data, offset, max_width)
  let at = offset.to_uint64()
  guard !all_one_data(data, offset, marker) else {
    raise Invalid(at, "element ID has the reserved all-ones value")
  }
  guard id_is_shortest(data, offset, marker) else {
    raise Invalid(at, "element ID is not the shortest valid VINT")
  }
  (data[offset:offset + marker.width].to_owned(), marker.width)
}

///|
/// Read one size field. Padded VINTs and the unknown-size sentinel keep their
/// original widths. Known values are required to fit UInt64.
pub fn decode_size(
  data : Bytes,
  offset~ : Int32 = 0,
  max_width~ : Int32 = 8,
) -> (Size, Int32) raise EbmlError {
  let marker = vint_marker(data, offset, max_width)
  if all_one_data(data, offset, marker) {
    return (Unknown, marker.width)
  }
  let mut value = marker_value(data, offset, marker).to_uint64()
  for byte in data[offset + marker.octet + 1:offset + marker.width] {
    guard value <= 0x00ffffffffffffffUL else {
      raise Limit(offset.to_uint64(), "element size exceeds UInt64")
    }
    value = (value << 8) | byte.to_uint64()
  }
  (Known(value), marker.width)
}

///|
fn known_size_fits(value : UInt64, width : Int32) -> Bool {
  // For a named UInt64 value, every width >= 10 has at least 70 data bits.
  width >= 10 || value < (1UL << (7 * width)) - 1UL
}

///|
fn size_width(size : Size) -> Int32 {
  match size {
    Unknown => 1
    Known(value) => {
      let mut width = 1
      while !known_size_fits(value, width) {
        width += 1
      }
      width
    }
  }
}

///|
/// Encode the shortest possible size by default, or preserve a requested
/// field width. Unknown size can be spelled at any supported width.
pub fn encode_size(size : Size, width~ : Int32 = 0) -> Bytes raise EbmlError {
  guard width >= 0 && width <= max_vint_width else {
    raise Limit(0UL, "VINT width must be within 0..256")
  }
  let width = if width == 0 { size_width(size) } else { width }
  let marker_octet = (width - 1) / 8
  let marker_mask = 0x80 >> ((width - 1) % 8)
  match size {
    Unknown =>
      Bytes::makei(width, index => {
        if index < marker_octet {
          b'\x00'
        } else if index == marker_octet {
          (marker_mask * 2 - 1).to_byte()
        } else {
          b'\xff'
        }
      })
    Known(value) => {
      guard known_size_fits(value, width) else {
        raise Invalid(0UL, "element size does not fit the requested VINT width")
      }
      Bytes::makei(width, index => {
        let remaining = width - 1 - index
        let value_byte = if remaining < 8 {
          ((value >> (remaining * 8)) & 0xffUL).to_int()
        } else {
          0
        }
        let mask = if index == marker_octet { marker_mask } else { 0 }
        (value_byte | mask).to_byte()
      })
    }
  }
}
