///|
fn equal_scalar(left : @ebml.PayloadValue, right : @ebml.PayloadValue) -> Bool {
  match (left, right) {
    (@ebml.UnsignedValue(a), @ebml.UnsignedValue(b)) => a == b
    (@ebml.SignedValue(a), @ebml.SignedValue(b)) => a == b
    (@ebml.FloatValue(a), @ebml.FloatValue(b)) =>
      a == b || (a.is_nan() && b.is_nan())
    (@ebml.AsciiValue(a), @ebml.AsciiValue(b)) => a == b
    (@ebml.Utf8Value(a), @ebml.Utf8Value(b)) => a == b
    (@ebml.DateValue(a), @ebml.DateValue(b)) => a == b
    (@ebml.BinaryValue(a), @ebml.BinaryValue(b)) => a == b
    _ => false
  }
}

///|
fn calendar_error() -> @ebml.EbmlError {
  @ebml.Invalid(0UL, "invalid RFC 3339 date literal in EBML schema")
}

///|
fn decimal_at(
  text : String,
  start : Int32,
  length : Int32,
) -> Int32 raise @ebml.EbmlError {
  if start + length > text.length() {
    raise calendar_error()
  }
  let mut value = 0
  for i in start..<(start + length) {
    let digit = text[i].to_int() - 48
    if digit < 0 || digit > 9 {
      raise calendar_error()
    }
    value = value * 10 + digit
  }
  value
}

///|
fn leap_year(year : Int32) -> Bool {
  year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

///|
fn month_days(year : Int32, month : Int32) -> Int32 {
  match month {
    2 => if leap_year(year) { 29 } else { 28 }
    4 | 6 | 9 | 11 => 30
    _ => 31
  }
}

///|
fn january_day(year : Int32) -> Int32 {
  let prior = year - 1
  365 * prior + prior / 4 - prior / 100 + prior / 400
}

///|
fn date_atom(text : String) -> Int64 raise @ebml.EbmlError {
  if text.length() < 11 || !(text[10] == 'T' || text[10] == 't') {
    return signed_atom(text)
  }
  if text.length() < 20 ||
    text[4] != '-' ||
    text[7] != '-' ||
    text[13] != ':' ||
    text[16] != ':' {
    raise calendar_error()
  }
  let y = decimal_at(text, 0, 4)
  let m = decimal_at(text, 5, 2)
  let d = decimal_at(text, 8, 2)
  let hour = decimal_at(text, 11, 2)
  let minute = decimal_at(text, 14, 2)
  let second = decimal_at(text, 17, 2)
  if y < 1 ||
    m < 1 ||
    m > 12 ||
    d < 1 ||
    d > month_days(y, m) ||
    hour > 23 ||
    minute > 59 ||
    second > 59 {
    raise calendar_error()
  }
  let mut at = 19
  let mut fraction = 0L
  if text[at] == '.' {
    at += 1
    let from = at
    while at < text.length() && text[at] >= '0' && text[at] <= '9' {
      at += 1
    }
    let n = at - from
    if n < 1 || n > 9 {
      raise calendar_error()
    }
    fraction = decimal_at(text, from, n).to_int64()
    for _ in n..<9 {
      fraction *= 10L
    }
  }
  if at >= text.length() {
    raise calendar_error()
  }
  let zone = match text[at] {
    'Z' | 'z' => {
      if at != text.length() - 1 {
        raise calendar_error()
      }
      0
    }
    '+' | '-' => {
      if text.length() != at + 6 || text[at + 3] != ':' {
        raise calendar_error()
      }
      let h = decimal_at(text, at + 1, 2)
      let m = decimal_at(text, at + 4, 2)
      if h > 23 || m > 59 {
        raise calendar_error()
      }
      (h * 3600 + m * 60) * (if text[at] == '-' { -1 } else { 1 })
    }
    _ => raise calendar_error()
  }
  let mut days = january_day(y) - january_day(2001) + d - 1
  for month in 1..<m {
    days += month_days(y, month)
  }
  let seconds = days.to_int64() * 86400L +
    (hour * 3600 + minute * 60 + second - zone).to_int64()
  if seconds < -9223372037L ||
    (seconds == -9223372037L && fraction < 145224192L) ||
    seconds > 9223372036L ||
    (seconds == 9223372036L && fraction > 854775807L) {
    raise @ebml.Limit(0UL, "calendar date exceeds the EBML signed 64-bit range")
  }
  if seconds < 0L {
    (seconds + 1L) * 1000000000L + (fraction - 1000000000L)
  } else {
    seconds * 1000000000L + fraction
  }
}
