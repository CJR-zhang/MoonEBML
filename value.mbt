///|
pub(all) enum PayloadValue {
  UnsignedValue(UInt64)
  SignedValue(Int64)
  FloatValue(Double)
  AsciiValue(String)
  Utf8Value(String)
  DateValue(Int64)
  BinaryValue(Bytes)
} derive(@debug.Debug)

///|
fn integer_payload(data : Bytes) -> UInt64 {
  let mut value = 0UL
  for byte in data {
    value = (value << 8) | byte.to_uint64()
  }
  value
}

///|
fn signed_payload(data : Bytes) -> Int64 {
  let width = data.length()
  let raw = integer_payload(data).reinterpret_as_int64()
  if width == 0 || width == 8 {
    raw
  } else {
    let shift = (8 - width) * 8
    raw << shift >> shift
  }
}

///|
fn check_integer_width(width : Int32) -> Unit raise EbmlError {
  guard width >= 0 && width <= 8 else {
    raise Invalid(0UL, "EBML integer payload must have 0..8 octets")
  }
}

///|
fn check_float_width(width : Int32) -> Unit raise EbmlError {
  guard width == 0 || width == 4 || width == 8 else {
    raise Invalid(0UL, "EBML float payload must have 0, 4 or 8 octets")
  }
}

///|
fn check_date_width(width : Int32) -> Unit raise EbmlError {
  guard width == 0 || width == 8 else {
    raise Invalid(0UL, "EBML date payload must have 0 or 8 octets")
  }
}

///|
fn text_end(data : Bytes) -> Int32 {
  for index, byte in data {
    if byte == b'\x00' {
      return index
    }
  }
  data.length()
}

///|
fn ascii_end(data : Bytes) -> Int32 raise EbmlError {
  let length = text_end(data)
  for index in 0..<length {
    guard data[index] >= b'\x20' && data[index] <= b'\x7e' else {
      raise Invalid(index.to_uint64(), "non-printable ASCII in string payload")
    }
  }
  length
}

///|
fn read_text(data : Bytes, length : Int32) -> String raise EbmlError {
  @utf8.decode(data[:length], ignore_bom=false) catch {
    @utf8.Malformed(suffix) =>
      raise Invalid(
        (length - suffix.length()).to_uint64(),
        "invalid UTF-8 payload",
      )
  }
}

///|
/// Validate data types and lengths. Master children are validated by the tree
/// reader. Schema defaults are resolved by the caller for empty payloads.
pub fn validate_payload(
  kind : ElementKind,
  data : Bytes,
) -> Unit raise EbmlError {
  match kind {
    Master | Binary => ()
    Unsigned | Signed => check_integer_width(data.length())
    Floating => check_float_width(data.length())
    Date => check_date_width(data.length())
    Ascii => ignore(ascii_end(data))
    Utf8 => ignore(read_text(data, text_end(data)))
  }
}

///|
pub fn decode_unsigned(data : Bytes) -> UInt64 raise EbmlError {
  check_integer_width(data.length())
  integer_payload(data)
}

///|
pub fn decode_signed(data : Bytes) -> Int64 raise EbmlError {
  check_integer_width(data.length())
  signed_payload(data)
}

///|
pub fn decode_float(data : Bytes) -> Double raise EbmlError {
  match data.length() {
    0 => 0.0
    4 =>
      Float::reinterpret_from_uint(integer_payload(data).to_uint()).to_double()
    8 => integer_payload(data).reinterpret_as_double()
    width => {
      check_float_width(width)
      0.0
    }
  }
}

///|
/// EBML strings terminate at their first NUL octet, including when there
/// are further nonzero octets in the stored field.
pub fn decode_ascii(data : Bytes) -> String raise EbmlError {
  read_text(data, ascii_end(data))
}

///|
pub fn decode_utf8(data : Bytes) -> String raise EbmlError {
  read_text(data, text_end(data))
}

///|
/// Signed nanoseconds since 2001-01-01T00:00:00 UTC.
pub fn decode_date(data : Bytes) -> Int64 raise EbmlError {
  check_date_width(data.length())
  signed_payload(data)
}

///|
fn render_integer(value : UInt64, width : Int32) -> Bytes {
  Bytes::makei(width, index => (value >> ((width - 1 - index) * 8)).to_byte())
}

///|
fn unsigned_fits(value : UInt64, width : Int32) -> Bool {
  width == 8 || value < 1UL << (width * 8)
}

///|
fn signed_fits(value : Int64, width : Int32) -> Bool {
  if width == 8 {
    true
  } else if width == 0 {
    value == 0L
  } else {
    let bound = 1L << (width * 8 - 1)
    value >= -bound && value < bound
  }
}

///|
/// Write an unsigned integer with the shortest nonempty spelling by default.
/// Width zero explicitly writes an empty payload when the value is zero.
pub fn encode_unsigned(
  value : UInt64,
  width~ : Int32 = -1,
) -> Bytes raise EbmlError {
  let mut width = width
  if width == -1 {
    width = 1
    while !unsigned_fits(value, width) {
      width += 1
    }
  }
  check_integer_width(width)
  guard unsigned_fits(value, width) else {
    raise Invalid(0UL, "unsigned integer does not fit the requested width")
  }
  render_integer(value, width)
}

///|
/// Write the shortest nonempty two's-complement spelling by default.
pub fn encode_signed(
  value : Int64,
  width~ : Int32 = -1,
) -> Bytes raise EbmlError {
  let mut width = width
  if width == -1 {
    width = 1
    while !signed_fits(value, width) {
      width += 1
    }
  }
  check_integer_width(width)
  guard signed_fits(value, width) else {
    raise Invalid(0UL, "signed integer does not fit the requested width")
  }
  render_integer(value.reinterpret_as_uint64(), width)
}

///|
/// Width four rounds to IEEE binary32. Width eight stores IEEE binary64.
pub fn encode_float(
  value : Double,
  width~ : Int32 = 8,
) -> Bytes raise EbmlError {
  let bits = value.reinterpret_as_uint64()
  match width {
    0 if bits == 0UL => b""
    4 =>
      render_integer(
        Float::from_double(value).reinterpret_as_uint().to_uint64(),
        4,
      )
    8 => render_integer(bits, 8)
    0 => raise Invalid(0UL, "only positive zero can use an empty float payload")
    _ => {
      check_float_width(width)
      b""
    }
  }
}

///|
/// Dates use a fixed eight-octet signed field by default.
pub fn encode_date(value : Int64, width~ : Int32 = 8) -> Bytes raise EbmlError {
  check_date_width(width)
  encode_signed(value, width~)
}

///|
fn pad_text(data : Bytes, pad_to : Int32) -> Bytes raise EbmlError {
  if pad_to == -1 || pad_to == data.length() {
    return data
  }
  guard pad_to >= data.length() else {
    raise Invalid(0UL, "text does not fit the requested payload width")
  }
  Bytes::makei(pad_to, index => {
    if index < data.length() {
      data[index]
    } else {
      b'\x00'
    }
  })
}

///|
/// Optionally pad to a fixed byte width with NUL octets for in-place edits.
pub fn encode_ascii(
  value : String,
  pad_to~ : Int32 = -1,
) -> Bytes raise EbmlError {
  let data = @utf8.encode(value[:])
  let length = ascii_end(data)
  guard length == data.length() else {
    raise Invalid(length.to_uint64(), "ASCII value contains NUL")
  }
  pad_text(data, pad_to)
}

///|
/// Encode a UTF-8 value without normalizing it. Embedded NUL is disallowed
/// because decoding would truncate the logical string at that point.
pub fn encode_utf8(
  value : String,
  pad_to~ : Int32 = -1,
) -> Bytes raise EbmlError {
  let data = @utf8.encode(value[:])
  let length = text_end(data)
  guard length == data.length() else {
    raise Invalid(length.to_uint64(), "UTF-8 value contains NUL")
  }
  guard read_text(data, length) == value else {
    raise Invalid(0UL, "string does not round-trip through UTF-8")
  }
  pad_text(data, pad_to)
}

///|
/// Decode a scalar or opaque binary payload. Master elements use tree APIs.
pub fn decode_payload(
  kind : ElementKind,
  data : Bytes,
) -> PayloadValue raise EbmlError {
  match kind {
    Master => raise Unsupported(0UL, "decode master children through the tree")
    Unsigned => UnsignedValue(decode_unsigned(data))
    Signed => SignedValue(decode_signed(data))
    Floating => FloatValue(decode_float(data))
    Ascii => AsciiValue(decode_ascii(data))
    Utf8 => Utf8Value(decode_utf8(data))
    Date => DateValue(decode_date(data))
    Binary => BinaryValue(data)
  }
}

///|
pub fn encode_payload(value : PayloadValue) -> Bytes raise EbmlError {
  match value {
    UnsignedValue(value) => encode_unsigned(value)
    SignedValue(value) => encode_signed(value)
    FloatValue(value) => encode_float(value)
    AsciiValue(value) => encode_ascii(value)
    Utf8Value(value) => encode_utf8(value)
    DateValue(value) => encode_date(value)
    BinaryValue(value) => value
  }
}
