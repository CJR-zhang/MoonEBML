///|
test "element ID boundaries are canonical and preserve their wire bytes" {
  let cases = [
    (0x80U, 1),
    (0xfeU, 1),
    (0x407fU, 2),
    (0x7ffeU, 2),
    (0x203fffU, 3),
    (0x3ffffeU, 3),
    (0x101fffffU, 4),
    (0x1a45dfa3U, 4),
    (0x1ffffffeU, 4),
  ]
  for pair in cases {
    let (raw, width) = pair
    let data = id(raw)
    let (decoded, consumed) = decode_id(data)
    assert_eq(data.length(), width)
    assert_eq(decoded, data)
    assert_eq(consumed, width)
  }
  for bytes in [b"\xff", b"\x40\x00", b"\x40\x7e", b"\x7f\xff", b"\x20\x3f\xfe"] {
    ignore(decode_id(bytes)) catch {
      Invalid(0UL, _) => continue
      error => raise error
    }
    fail("a reserved or padded ID was accepted")
  }
}

///|
test "canonical wide IDs retain leading-marker octets instead of reducing to integers" {
  let nine = b"\x00\x80\xff\xff\xff\xff\xff\xff\xff"
  let ten = b"\x00\x40\x7f\xff\xff\xff\xff\xff\xff\xff"
  let seventeen = b"\x00\x00\x80\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff"
  for pair in [(nine, 9), (ten, 10), (seventeen, 17)] {
    let (bytes, width) = pair
    let (decoded, consumed) = decode_id(bytes, max_width=width)
    assert_eq(decoded, bytes)
    assert_eq(consumed, width)
  }
  let reserved = b"\x00\xff\xff\xff\xff\xff\xff\xff\xff"
  try {
    ignore(decode_id(reserved, max_width=9))
    fail("all-ones wide element ID was accepted")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
}

///|
test "size transitions reserve the all-ones byte pattern at all widths" {
  assert_eq(encode_size(Known(0UL)), b"\x80")
  assert_eq(encode_size(Known(126UL)), b"\xfe")
  assert_eq(encode_size(Known(127UL)), b"\x40\x7f")
  assert_eq(encode_size(Known(63UL), width=2), b"\x40\x3f")
  assert_eq(decode_size(b"\x40\x3f"), (Known(63UL), 2))
  for width in 1..<=9 {
    let maximum = (1UL << (7 * width)) - 2UL
    let maximum_bytes = encode_size(Known(maximum))
    let next_bytes = encode_size(Known(maximum + 1UL))
    let sentinel = encode_size(Unknown, width~)
    assert_eq(maximum_bytes.length(), width)
    assert_eq(next_bytes.length(), width + 1)
    assert_eq(
      decode_size(maximum_bytes, max_width=width),
      (Known(maximum), width),
    )
    assert_eq(decode_size(sentinel, max_width=width), (Unknown, width))
  }
  try {
    ignore(encode_size(Known(127UL), width=1))
    fail("the reserved size sentinel was used for a known size")
  } catch {
    Invalid(0UL, _) => ()
    error => raise error
  }
}

///|
test "known wide values stay within UInt64 while unknown values use all payload bits" {
  let highest = 0xffffffffffffffffUL
  let wire = b"\x00\x40\xff\xff\xff\xff\xff\xff\xff\xff"
  assert_eq(encode_size(Known(highest)), wire)
  assert_eq(decode_size(wire, max_width=10), (Known(highest), 10))
  let wide = encode_size(Known(highest), width=max_vint_width)
  let unknown = encode_size(Unknown, width=max_vint_width)
  assert_eq(
    decode_size(wide, max_width=max_vint_width),
    (Known(highest), max_vint_width),
  )
  assert_eq(
    decode_size(unknown, max_width=max_vint_width),
    (Unknown, max_vint_width),
  )
  try {
    ignore(
      decode_size(b"\x00\x41\x00\x00\x00\x00\x00\x00\x00\x00", max_width=10),
    )
    fail("oversize UInt64 was accepted")
  } catch {
    Limit(0UL, _) => ()
    error => raise error
  }
}

///|
test "offset-based VINT reads bound widths and distinguish truncation" {
  let (element, width) = decode_id(b"\x00\x42\x86\x00", offset=1)
  assert_eq(element, id(0x4286U))
  assert_eq(width, 2)
  assert_eq(decode_size(b"\xff\x81\xff", offset=1), (Known(1UL), 1))
  try {
    ignore(decode_id(b"\x00\x42", offset=1))
    fail("truncated ID was accepted")
  } catch {
    Truncated(1UL, 2) => ()
    error => raise error
  }
  try {
    ignore(decode_id(b"\x00\x42", offset=1, max_width=1))
    fail("width limit was ignored")
  } catch {
    Limit(1UL, _) => ()
    error => raise error
  }
  try {
    ignore(decode_size(b"\x00", max_width=9))
    fail("the absent cross-octet marker was accepted")
  } catch {
    Truncated(0UL, 2) => ()
    error => raise error
  }
}
