///|
pub let ebml_id : Bytes = b"\x1a\x45\xdf\xa3"

///|
pub let crc_id : Bytes = b"\xbf"

///|
pub let void_id : Bytes = b"\xec"

///|
pub(all) struct Extension {
  name : String
  version : UInt64
} derive(Eq, Debug)

///|
pub(all) struct DocumentHeader {
  element : ElementHeader
  ebml_version : UInt64
  ebml_read_version : UInt64
  doc_type : String
  doc_version : UInt64
  doc_read_version : UInt64
  max_id_width : Int32
  max_size_width : Int32
  extensions : Array[Extension]
} derive(Eq, Debug)

///|
fn known_end(element : ElementHeader) -> UInt64 raise EbmlError {
  match element.end_offset() {
    Some(end) => end
    None => raise Invalid(element.offset, "element requires a finite size")
  }
}

///|
fn header_unsigned(
  source : Source,
  element : ElementHeader,
  fallback~ : UInt64 = 0UL,
) -> UInt64 raise EbmlError {
  let data = element.read_payload(source, max_bytes=8)
  if data.is_empty() {
    return fallback
  }
  decode_unsigned(data) catch {
    error => raise at_wire_offset(error, element.payload_offset)
  }
}

///|
fn header_string(
  source : Source,
  element : ElementHeader,
  budget : Int32,
) -> String raise EbmlError {
  let data = element.read_payload(source, max_bytes=budget)
  let value = decode_ascii(data) catch {
    error => raise at_wire_offset(error, element.payload_offset)
  }
  if value.length() == 0 {
    raise Invalid(element.payload_offset, "required header text is empty")
  }
  value
}

///|
fn header_checksum(
  element : ElementHeader,
  parent : ElementHeader,
) -> Unit raise EbmlError {
  if element.offset != parent.payload_offset || element.size != Known(4UL) {
    raise Invalid(
      element.offset,
      "CRC must be the first child and contain four bytes",
    )
  }
}

///|
fn read_extension(
  source : Source,
  item : ElementHeader,
  max_header_bytes : Int32,
) -> Extension raise EbmlError {
  let end = known_end(item)
  let mut at = item.payload_offset
  let mut name : String? = None
  let mut version : UInt64? = None
  while at < end {
    let field = source.element_at(at, bound=end)
    at = known_end(field)
    match field.id {
      b"\x42\x83" => {
        if name is Some(_) {
          raise Invalid(field.offset, "duplicate DocTypeExtensionName")
        }
        name = Some(header_string(source, field, max_header_bytes))
      }
      b"\x42\x84" => {
        if version is Some(_) {
          raise Invalid(field.offset, "duplicate DocTypeExtensionVersion")
        }
        version = Some(header_unsigned(source, field))
      }
      b"\xbf" => header_checksum(field, item)
      _ => ()
    }
  }
  match (name, version) {
    (Some(name), Some(version)) =>
      if version != 0UL {
        { name, version, }
      } else {
        raise Invalid(item.offset, "DocTypeExtensionVersion must be positive")
      }
    _ => raise Invalid(item.offset, "incomplete DocTypeExtension")
  }
}

///|
/// Process the independent EBML envelope before applying the body's DocType
/// schema. Unknown finite header additions can be skipped by older readers.
pub fn Source::document_header(
  self : Source,
  offset~ : UInt64 = 0UL,
  max_header_bytes~ : Int32 = 64 * 1024,
  max_width~ : Int32 = 32,
) -> DocumentHeader raise EbmlError {
  let element = self.element_at(offset)
  if element.id != ebml_id {
    raise Invalid(offset, "expected an EBML header")
  }
  let end = known_end(element)
  if max_header_bytes <= 0 ||
    end - element.payload_offset > max_header_bytes.to_uint64() {
    raise Limit(offset, "EBML header exceeds the configured byte budget")
  }
  let fields : Map[Bytes, Bool] = Map([])
  let extensions : Array[Extension] = []
  let names : Map[String, Bool] = Map([])
  let mut at = element.payload_offset
  let mut ebml_version = 1UL
  let mut ebml_read_version = 1UL
  let mut doc_version = 1UL
  let mut doc_read_version = 1UL
  let mut max_id_width = 4UL
  let mut max_size_width = 8UL
  let mut doc_type : String? = None
  while at < end {
    let field = self.element_at(at, bound=end)
    at = known_end(field)
    match field.id {
      b"\x42\x86"
      | b"\x42\xf7"
      | b"\x42\xf2"
      | b"\x42\xf3"
      | b"\x42\x82"
      | b"\x42\x87"
      | b"\x42\x85" => {
        if fields.contains(field.id) {
          raise Invalid(field.offset, "duplicate singleton EBML header element")
        }
        fields[field.id] = true
      }
      _ => ()
    }
    match field.id {
      b"\x42\x86" => ebml_version = header_unsigned(self, field, fallback=1UL)
      b"\x42\xf7" =>
        ebml_read_version = header_unsigned(self, field, fallback=1UL)
      b"\x42\xf2" => max_id_width = header_unsigned(self, field, fallback=4UL)
      b"\x42\xf3" => max_size_width = header_unsigned(self, field, fallback=8UL)
      b"\x42\x82" =>
        doc_type = Some(header_string(self, field, max_header_bytes))
      b"\x42\x87" => doc_version = header_unsigned(self, field, fallback=1UL)
      b"\x42\x85" =>
        doc_read_version = header_unsigned(self, field, fallback=1UL)
      b"\x42\x81" => {
        let extension = read_extension(self, field, max_header_bytes)
        if names.contains(extension.name) {
          raise Invalid(field.offset, "duplicate DocTypeExtension name")
        }
        names[extension.name] = true
        extensions.push(extension)
      }
      b"\xbf" => header_checksum(field, element)
      _ => ()
    }
  }
  guard doc_type is Some(doc_type) else {
    raise Invalid(offset, "required DocType is missing")
  }
  if ebml_read_version == 0UL ||
    ebml_version < ebml_read_version ||
    doc_read_version == 0UL ||
    doc_version < doc_read_version {
    raise Invalid(offset, "invalid EBML or DocType version relationship")
  }
  if ebml_read_version > 1UL {
    raise Unsupported(offset, "unsupported minimum EBML read version")
  }
  if max_id_width < 4UL || max_size_width == 0UL {
    raise Invalid(offset, "invalid declared ID or size field width")
  }
  if max_width <= 0 ||
    max_width > max_vint_width ||
    max_id_width > max_width.to_uint64() ||
    max_size_width > max_width.to_uint64() {
    raise Limit(offset, "declared ID or size field width exceeds scan limit")
  }
  {
    element,
    ebml_version,
    ebml_read_version,
    doc_type,
    doc_version,
    doc_read_version,
    max_id_width: max_id_width.to_int(),
    max_size_width: max_size_width.to_int(),
    extensions,
  }
}
