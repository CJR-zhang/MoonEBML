///|
test "typed integers handle their shortest encodings, sign extension and explicit widths" {
  assert_eq(decode_unsigned(b""), 0UL)
  assert_eq(decode_signed(b""), 0L)
  assert_eq(encode_unsigned(0UL), b"\x00")
  assert_eq(encode_unsigned(0UL, width=0), b"")
  assert_eq(encode_unsigned(256UL, width=3), b"\x00\x01\x00")
  assert_eq(encode_signed(0L), b"\x00")
  assert_eq(encode_signed(0L, width=0), b"")
  assert_eq(encode_signed(-128L), b"\x80")
  assert_eq(encode_signed(-129L), b"\xff\x7f")
  assert_eq(encode_signed(127L), b"\x7f")
  assert_eq(encode_signed(128L), b"\x00\x80")
  assert_eq(encode_signed(-2L, width=2), b"\xff\xfe")
  assert_eq(encode_signed(-2L, width=8), b"\xff\xff\xff\xff\xff\xff\xff\xfe")
  assert_eq(decode_signed(b"\xff\x7f"), -129L)
  assert_eq(decode_signed(b"\x00\x80"), 128L)
  assert_eq(
    decode_signed(b"\x80\x00\x00\x00\x00\x00\x00\x00"),
    0x8000000000000000UL.reinterpret_as_int64(),
  )
  assert_eq(
    decode_unsigned(b"\xff\xff\xff\xff\xff\xff\xff\xff"),
    0xffffffffffffffffUL,
  )
}

///|
test "integer width violations report structural errors" {
  try {
    ignore(encode_unsigned(256UL, width=1))
    fail("too-small unsigned width was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
  try {
    ignore(encode_signed(128L, width=1))
    fail("too-small signed width was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
  try {
    validate_payload(Unsigned, b"123456789")
    fail("nine-octet unsigned value was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
}

///|
test "binary32 and binary64 floats and date offsets are big-endian" {
  assert_eq(decode_float(b""), 0.0)
  assert_eq(decode_float(b"\x3f\xc0\x00\x00"), 1.5)
  assert_eq(decode_float(b"\xbf\xf8\x00\x00\x00\x00\x00\x00"), -1.5)
  assert_eq(encode_float(1.5, width=4), b"\x3f\xc0\x00\x00")
  assert_eq(encode_float(-1.5), b"\xbf\xf8\x00\x00\x00\x00\x00\x00")
  assert_eq(encode_float(0.0, width=0), b"")
  let negative_zero = decode_float(b"\x80\x00\x00\x00")
  assert_eq(negative_zero.reinterpret_as_uint64(), 0x8000000000000000UL)
  assert_eq(encode_float(negative_zero, width=4), b"\x80\x00\x00\x00")
  assert_true(decode_float(b"\x7f\xc0\x00\x00").is_nan())
  assert_true(decode_float(b"\x7f\x80\x00\x00").is_inf())
  assert_eq(decode_date(b""), 0L)
  assert_eq(decode_date(b"\xff\xff\xff\xff\xff\xff\xff\xff"), -1L)
  assert_eq(encode_date(-1L), b"\xff\xff\xff\xff\xff\xff\xff\xff")
  assert_eq(encode_date(0L, width=0), b"")
  try {
    validate_payload(Floating, b"\x00")
    fail("one-octet float was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
  try {
    validate_payload(Date, b"\x00\x00\x00\x00")
    fail("four-octet date was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
}

///|
test "string values use printable ASCII, valid UTF-8 and first-NUL termination" {
  assert_eq(decode_ascii(b"ASCII ~\x00\xff"), "ASCII ~")
  assert_eq(decode_ascii(b"\x00\xff"), "")
  assert_eq(decode_utf8(b"\xe6\xb1\x89\x00\xff"), "汉")
  assert_eq(decode_utf8(b"\xef\xbb\xbfX"), "\u{feff}X")
  assert_eq(encode_ascii("AB", pad_to=4), b"AB\x00\x00")
  assert_eq(
    encode_utf8("汉🙂", pad_to=9),
    b"\xe6\xb1\x89\xf0\x9f\x99\x82\x00\x00",
  )
  assert_eq(encode_utf8("\u{feff}X"), b"\xef\xbb\xbfX")
  try {
    ignore(decode_ascii(b"a\x7f"))
    fail("ASCII DEL was accepted")
  } catch {
    Invalid(1UL, _) => ()
    error => raise error
  }
  for
    malformed in [
      b"X\xc0\x80", b"X\xed\xa0\x80", b"X\xf0\x9f\x99", b"X\xe2\x00",
    ] {
    ignore(decode_utf8(malformed)) catch {
      Invalid(1UL, _) => continue
      error => raise error
    }
    fail("invalid UTF-8 prefix was accepted")
  }
  try {
    ignore(encode_utf8("a\u{0}b"))
    fail("an embedded NUL was written as a logical string value")
  } catch {
    Invalid(1UL, _) => ()
    error => raise error
  }
}

///|
test "generic payload codecs support binary and keep masters in the tree API" {
  let binary = b"\xff\x00\x81"
  match decode_payload(Binary, binary) {
    BinaryValue(data) => assert_eq(data, binary)
    _ => fail("binary data did not stay opaque")
  }
  assert_eq(encode_payload(BinaryValue(binary)), binary)
  assert_eq(encode_payload(UnsignedValue(256UL)), b"\x01\x00")
  assert_eq(encode_payload(SignedValue(-128L)), b"\x80")
  assert_eq(
    encode_payload(FloatValue(1.0)),
    b"\x3f\xf0\x00\x00\x00\x00\x00\x00",
  )
  assert_eq(encode_payload(AsciiValue("test")), b"test")
  assert_eq(encode_payload(Utf8Value("汉")), b"\xe6\xb1\x89")
  assert_eq(encode_payload(DateValue(1L)), b"\x00\x00\x00\x00\x00\x00\x00\x01")
  validate_payload(Master, b"")
  try {
    ignore(decode_payload(Master, b""))
    fail("scalar decoder accepted a Master")
  } catch {
    Unsupported(0UL, _) => ()
    error => raise error
  }
}
