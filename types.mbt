///|
pub(all) suberror EbmlError {
  Invalid(UInt64, String)
  Truncated(UInt64, Int32)
  Limit(UInt64, String)
  Unsupported(UInt64, String)
} derive(Debug)

///|
pub(all) enum ElementKind {
  Master
  Unsigned
  Signed
  Floating
  Ascii
  Utf8
  Date
  Binary
} derive(Eq, Debug)

///|
pub(all) enum Size {
  Known(UInt64)
  Unknown
} derive(Eq, Debug)
