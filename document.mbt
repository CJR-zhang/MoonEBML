///|
pub(all) struct DocumentDraft {
  doc_type : String
  doc_version : UInt64
  doc_read_version : UInt64
  max_id_width : Int32
  max_size_width : Int32
  extensions : Array[Extension]
  checksum : Bool
}

///|
pub fn DocumentDraft::new(
  doc_type : String,
  doc_version~ : UInt64 = 1UL,
  doc_read_version~ : UInt64 = 1UL,
) -> DocumentDraft {
  {
    doc_type,
    doc_version,
    doc_read_version,
    max_id_width: 4,
    max_size_width: 8,
    extensions: [],
    checksum: false,
  }
}

///|
fn header_number(code : UInt32, value : UInt64) -> ElementDraft raise EbmlError {
  ElementDraft::leaf(id(code), encode_unsigned(value))
}

///|
fn header_text(code : UInt32, value : String) -> ElementDraft raise EbmlError {
  if value.length() == 0 {
    raise Invalid(0UL, "a required header string is empty")
  }
  ElementDraft::leaf(id(code), encode_ascii(value))
}

///|
pub fn DocumentDraft::envelope(
  self : DocumentDraft,
) -> ElementDraft raise EbmlError {
  if self.doc_read_version == 0UL || self.doc_read_version > self.doc_version {
    raise Invalid(0UL, "invalid document version and minimum read version")
  }
  if self.max_id_width < 4 ||
    self.max_id_width > max_vint_width ||
    self.max_size_width < 1 ||
    self.max_size_width > max_vint_width {
    raise Invalid(0UL, "invalid envelope ID or size width declaration")
  }
  let children = [
    header_number(0x4286U, 1UL),
    header_number(0x42f7U, 1UL),
    header_number(0x42f2U, self.max_id_width.to_uint64()),
    header_number(0x42f3U, self.max_size_width.to_uint64()),
    header_text(0x4282U, self.doc_type),
    header_number(0x4287U, self.doc_version),
    header_number(0x4285U, self.doc_read_version),
  ]
  let names : Map[String, Bool] = Map([])
  for extension in self.extensions {
    if extension.version == 0UL || names.contains(extension.name) {
      raise Invalid(0UL, "invalid or duplicate DocType extension")
    }
    names[extension.name] = true
    children.push(
      ElementDraft::master(id(0x4281U), [
        header_text(0x4283U, extension.name),
        header_number(0x4284U, extension.version),
      ]),
    )
  }
  ElementDraft::master(ebml_id, children, checksum=self.checksum)
}

///|
/// Encode and validate a complete independent EBML document. Use the raw
/// packet writer for application-specific bytes without schema validation.
pub fn encode_document(
  header : DocumentDraft,
  profile : Profile,
  body : Array[ElementDraft],
  limits~ : WriteLimits = WriteLimits::default(),
) -> Bytes raise EbmlError {
  if header.doc_type != profile.doc_type {
    raise Invalid(0UL, "draft DocType does not match the supplied profile")
  }
  let roots = [header.envelope()]
  roots.append(body)
  let bytes = encode_elements(roots, limits~)
  let options = {
    ..ScanOptions::default(),
    max_depth: limits.max_depth,
    max_elements: limits.max_elements,
    max_field_width: header.max_id_width.max(header.max_size_width).max(8),
    reject_unknown: true,
  }
  let index = Index::build(Source::from_bytes(bytes), [profile], options~)
  if index.document_count() != 1 {
    raise Invalid(0UL, "a document draft must have exactly one envelope")
  }
  ignore(index.verify())
  bytes
}
