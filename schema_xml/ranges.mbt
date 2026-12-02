///|
priv enum Condition {
  Lower(String, Bool)
  Upper(String, Bool)
  Equal(String, Bool)
}

///|
fn pieces(text : String) -> Array[Condition] raise @ebml.EbmlError {
  let safe = text.replace_all(old=" ", new="")
  let pair = safe.split(",").map(value => value.to_owned()).collect()
  if pair.length() == 2 {
    let lo = pieces(pair[0])
    let hi = pieces(pair[1])
    if lo.length() != 1 ||
      hi.length() != 1 ||
      !(lo[0] is Lower(_, _)) ||
      !(hi[0] is Upper(_, _)) {
      raise @ebml.Invalid(0UL, "invalid compound numeric range")
    }
    return [lo[0], hi[0]]
  }
  if pair.length() != 1 || safe.is_empty() {
    raise @ebml.Invalid(0UL, "invalid numeric range")
  }
  if safe.has_prefix(">=") {
    return [Lower(safe[2:].to_owned(), true)]
  }
  if safe.has_prefix("<=") {
    return [Upper(safe[2:].to_owned(), true)]
  }
  if safe.has_prefix(">") {
    return [Lower(safe[1:].to_owned(), false)]
  }
  if safe.has_prefix("<") {
    return [Upper(safe[1:].to_owned(), false)]
  }
  if safe.has_prefix("not") {
    return [Equal(safe[3:].to_owned(), false)]
  }
  if safe.length() > 10 && (safe[10] == 'T' || safe[10] == 't') {
    return [Equal(safe, true)]
  }
  for i in 1..<safe.length() {
    if safe[i] == '-' &&
      safe[i - 1] != 'p' &&
      safe[i - 1] != 'P' &&
      safe[i - 1] != 'e' &&
      safe[i - 1] != 'E' {
      return [
        Lower(safe[:i].to_owned(), true),
        Upper(safe[i + 1:].to_owned(), true),
      ]
    }
  }
  [Equal(safe, true)]
}

///|
fn[T : Compare] make_predicate(
  expression : String,
  read : (String) -> T raise @ebml.EbmlError,
) -> ((T) -> Bool) raise @ebml.EbmlError {
  let checks : Array[(T) -> Bool] = []
  for condition in pieces(expression) {
    let guard_value = match condition {
      Lower(value, _) | Upper(value, _) | Equal(value, _) => read(value)
    }
    let predicate : (T) -> Bool = match condition {
      Lower(_, inclusive) =>
        input => input > guard_value || (inclusive && input == guard_value)
      Upper(_, inclusive) =>
        input => input < guard_value || (inclusive && input == guard_value)
      Equal(_, expected) => input => (input == guard_value) == expected
    }
    checks.push(predicate)
  }
  input => checks.all(check => check(input))
}

///|
fn unsigned_atom(text : String) -> UInt64 raise @ebml.EbmlError {
  try {
    if text.has_prefix("0x") {
      @string.parse_uint64(text[2:], base=16)
    } else {
      @string.parse_uint64(text[:])
    }
  } catch {
    _ => raise @ebml.Invalid(0UL, "invalid unsigned schema value \{text}")
  }
}

///|
fn signed_atom(text : String) -> Int64 raise @ebml.EbmlError {
  @string.parse_int64(text[:]) catch {
    _ => raise @ebml.Invalid(0UL, "invalid signed schema value \{text}")
  }
}

///|
fn float_atom(text : String) -> Double raise @ebml.EbmlError {
  let negative = text.has_prefix("-")
  let unsigned = if negative { text[1:].to_owned() } else { text }
  if unsigned.has_prefix("0x") {
    let chunks = unsigned[2:]
      .to_owned()
      .split("p")
      .map(v => v.to_owned())
      .collect()
    if chunks.length() != 2 {
      raise @ebml.Invalid(0UL, "malformed hexadecimal float \{text}")
    }
    let exponent = @string.parse_int(chunks[1][:]) catch {
      _ => raise @ebml.Invalid(0UL, "malformed hexadecimal float exponent")
    }
    if exponent < -4096 || exponent > 4096 {
      raise @ebml.Limit(0UL, "hexadecimal float exponent exceeds limit")
    }
    let digits = chunks[0]
    let mut value = 0.0
    let mut scale = 0.0
    let mut seen = false
    let mut point = false
    for i in 0..<digits.length() {
      if digits[i] == '.' && !point {
        point = true
        scale = 1.0
      } else {
        let digit = @string.parse_int(digits[i:i + 1], base=16) catch {
          _ => raise @ebml.Invalid(0UL, "invalid hexadecimal float digit")
        }
        seen = true
        if point {
          scale = scale / 16.0
          value += digit.to_double() * scale
        } else {
          value = value * 16.0 + digit.to_double()
        }
      }
    }
    if !seen {
      raise @ebml.Invalid(0UL, "missing hexadecimal mantissa")
    }
    if exponent < 0 {
      for _ in 0..<(0 - exponent) {
        value /= 2.0
      }
    } else {
      for _ in 0..<exponent {
        value *= 2.0
      }
    }
    return if negative { -value } else { value }
  }
  @string.parse_double(text[:]) catch {
    _ => raise @ebml.Invalid(0UL, "invalid floating schema value \{text}")
  }
}

///|
fn numeric_predicate(
  kind : @ebml.ElementKind,
  expr : String,
) -> ((@ebml.PayloadValue) -> Bool) raise @ebml.EbmlError {
  match kind {
    Unsigned => {
      let check = make_predicate(expr, unsigned_atom)
      value => value is @ebml.UnsignedValue(number) && check(number)
    }
    Signed => {
      let check = make_predicate(expr, signed_atom)
      value => value is @ebml.SignedValue(number) && check(number)
    }
    Floating => {
      let check = make_predicate(expr, float_atom)
      value => {
        value is @ebml.FloatValue(number) && !number.is_nan() && check(number)
      }
    }
    Date => {
      let check = make_predicate(expr, date_atom)
      value => value is @ebml.DateValue(number) && check(number)
    }
    _ =>
      raise @ebml.Unsupported(0UL, "numeric range requires a numeric payload")
  }
}

///|
fn default_bytes(
  kind : @ebml.ElementKind,
  text : String,
) -> Bytes raise @ebml.EbmlError {
  match kind {
    Unsigned => @ebml.encode_unsigned(unsigned_atom(text))
    Signed => @ebml.encode_signed(signed_atom(text))
    Floating => @ebml.encode_float(float_atom(text))
    Ascii => @ebml.encode_ascii(text)
    Utf8 => @ebml.encode_utf8(text)
    Binary => xml_id(text)
    Date => @ebml.encode_date(date_atom(text))
    _ => raise @ebml.Unsupported(0UL, "this kind cannot use a lexical default")
  }
}
