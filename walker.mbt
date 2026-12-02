///|
/// Resolve an EBML DocType to its structural schema and supported read version.
pub(all) struct Profile {
  doc_type : String
  read_version : UInt64
  schema : Schema
}

///|
pub(all) struct ScanOptions {
  max_depth : Int32
  max_elements : Int32
  max_header_bytes : Int32
  max_field_width : Int32
  reject_unknown : Bool
  check_occurrences : Bool
} derive(Eq, Debug)

///|
pub fn ScanOptions::default() -> ScanOptions {
  {
    max_depth: 128,
    max_elements: 2_000_000,
    max_header_bytes: 64 * 1024,
    max_field_width: 32,
    reject_unknown: false,
    check_occurrences: true,
  }
}

///|
pub(all) enum ScanEvent {
  DocumentStart(DocumentHeader)
  Open(ElementHeader, Rule)
  Leaf(ElementHeader, Rule?)
  Close(ElementHeader, UInt64, ElementHeader?)
  DocumentEnd(UInt64)
}

///|
priv struct WalkFrame {
  element : ElementHeader
  finite_end : UInt64?
  bound : UInt64
  counts : Map[Bytes, Int32]
  mut checksum : ElementHeader?
}

///|
priv struct ActiveDocument {
  header : DocumentHeader
  profile : Profile
  mut root_started : Bool
  root_counts : Map[Bytes, Int32]
}

///|
pub struct Walker {
  priv source : Source
  priv profiles : Map[String, Profile]
  priv options : ScanOptions
  priv stack : Array[WalkFrame]
  priv mut cursor : UInt64
  priv mut active : ActiveDocument?
  priv mut total : Int32
  priv mut failure : EbmlError?
}

///|
pub fn Walker::new(
  source : Source,
  profiles : Array[Profile],
  options~ : ScanOptions = ScanOptions::default(),
) -> Walker raise EbmlError {
  if options.max_depth <= 0 ||
    options.max_elements <= 0 ||
    options.max_header_bytes <= 0 ||
    options.max_field_width < 8 ||
    options.max_field_width > max_vint_width {
    raise Limit(0UL, "invalid scan resource settings")
  }
  let by_type : Map[String, Profile] = Map([])
  for profile in profiles {
    if profile.doc_type.length() == 0 ||
      profile.read_version == 0UL ||
      by_type.contains(profile.doc_type) {
      raise Invalid(0UL, "empty, duplicate, or invalid scan profile")
    }
    by_type[profile.doc_type] = profile
  }
  if by_type.is_empty() {
    raise Invalid(0UL, "at least one DocType profile is required")
  }
  {
    source,
    profiles: by_type,
    options,
    stack: [],
    cursor: 0UL,
    active: None,
    total: 0,
    failure: None,
  }
}

///|
pub fn Walker::position(self : Walker) -> UInt64 {
  self.cursor
}

///|
fn rule_in_version(rule : Rule, version : UInt64) -> Bool {
  rule.since.to_uint64() <= version &&
  (match rule.until {
    Some(last) => version <= last.to_uint64()
    None => true
  })
}

///|
fn resolved_count(rule : Rule, observed : Int32) -> Int32 {
  if observed == 0 && rule.default_payload is Some(_) {
    1
  } else {
    observed
  }
}

///|
fn Walker::close_frame(
  self : Walker,
  document : ActiveDocument,
) -> ScanEvent raise EbmlError {
  guard self.stack.last() is Some(frame) else {
    raise Invalid(self.cursor, "no master to close")
  }
  document.profile.schema.check_length(
    frame.element.id,
    self.cursor - frame.element.payload_offset,
    frame.element.offset,
  )
  if self.options.check_occurrences {
    let rules = document.profile.schema.children(Some(frame.element.id))
    rules.append(document.profile.schema.global_children(self.ancestors()))
    for rule in rules {
      if rule_in_version(rule, document.header.doc_version) {
        let actual = resolved_count(
          rule,
          frame.counts.get(rule.id).unwrap_or(0),
        )
        if actual < rule.min_occurs {
          raise Invalid(
            frame.element.offset,
            "missing required child {rule.name}",
          )
        }
      }
    }
  }
  ignore(self.stack.pop())
  Close(frame.element, self.cursor, frame.checksum)
}

///|
/// Determine whether this element belongs to an ancestor of the current frame.
/// A finite frame cannot be closed by a schema path. Global elements bypass this
/// lookup and therefore never trigger closure of an unknown-size master.
fn Walker::can_end_unknown(self : Walker, rule : Rule) -> Bool {
  for i = self.stack.length() - 1; i >= 0; i = i - 1 {
    let frame = self.stack[i]
    if frame.finite_end is Some(_) {
      return false
    }
    let parent = if i == 0 { None } else { Some(self.stack[i - 1].element.id) }
    if rule.at_parent(parent) {
      return true
    }
  }
  false
}

///|
fn Walker::count(
  self : Walker,
  counts : Map[Bytes, Int32],
  rule : Rule,
  at : UInt64,
) -> Unit raise EbmlError {
  if self.options.check_occurrences {
    let actual = counts.get(rule.id).unwrap_or(0) + 1
    if rule.max_occurs is Some(limit) && actual > limit {
      raise Invalid(at, "too many occurrences of {rule.name}")
    }
    counts[rule.id] = actual
  }
}

///|
fn Walker::start_document(self : Walker) -> ScanEvent? raise EbmlError {
  if self.cursor == self.source.length {
    return None
  }
  let header = self.source.document_header(
    offset=self.cursor,
    max_header_bytes=self.options.max_header_bytes,
    max_width=self.options.max_field_width,
  )
  guard self.profiles.get(header.doc_type) is Some(profile) else {
    raise Unsupported(
      header.element.offset,
      "no schema for DocType {header.doc_type}",
    )
  }
  if header.doc_read_version > profile.read_version {
    raise Unsupported(
      header.element.offset,
      "DocType read version exceeds profile",
    )
  }
  self.cursor = known_end(header.element)
  self.active = Some({
    header,
    profile,
    root_started: false,
    root_counts: Map([]),
  })
  Some(DocumentStart(header))
}

///|
fn Walker::end_document(
  self : Walker,
  document : ActiveDocument,
) -> ScanEvent raise EbmlError {
  if !document.root_started {
    raise Invalid(self.cursor, "no root element in EBML document")
  }
  if self.options.check_occurrences {
    for rule in document.profile.schema.global_children([]) {
      if rule_in_version(rule, document.header.doc_version) &&
        !rule.allows_count(document.root_counts.get(rule.id).unwrap_or(0)) {
        raise Invalid(
          self.cursor,
          "missing required document-level global \{rule.name}",
        )
      }
    }
  }
  self.active = None
  DocumentEnd(self.cursor)
}

///|
fn Walker::ancestors(self : Walker) -> Array[Bytes] {
  self.stack.map(frame => frame.element.id)
}

///|
fn Walker::prepare_body(self : Walker) -> (WalkFrame?, UInt64) {
  let frame = self.stack.last()
  let bound = match frame {
    Some(frame) => frame.bound
    None => self.source.length
  }
  (frame, bound)
}

///|
fn Walker::advance(self : Walker) -> ScanEvent? raise EbmlError {
  guard self.active is Some(document) else { return self.start_document() }
  let (frame, bound) = self.prepare_body()
  if self.cursor == bound {
    return Some(
      if frame is Some(_) {
        self.close_frame(document)
      } else {
        self.end_document(document)
      },
    )
  }
  // A following header uses envelope widths, independently of the previous body.
  let max_id = document.header.max_id_width
  let max_size = document.header.max_size_width
  let id_at = vint_field(self.source, self.cursor, bound, max_id)
  if id_at == ebml_id {
    return Some(
      match frame {
        None => self.end_document(document)
        Some(frame) =>
          if frame.finite_end is None && bound == self.source.length {
            self.close_frame(document)
          } else {
            raise Invalid(self.cursor, "EBML header inside a finite element")
          }
      },
    )
  }
  let element = self.source.element_at(self.cursor, bound~, max_id~, max_size~)
  let parent = frame.map(fn(frame) { frame.element.id })
  let schema = document.profile.schema
  let global = schema.global_declaration(element.id) is Some(_)
  let rule = if global {
    match schema.global_at(element.id, self.ancestors()) {
      Some(rule) => Some(rule)
      None =>
        raise Invalid(
          element.offset,
          "global element outside its declared scope",
        )
    }
  } else {
    schema.lookup(element.id)
  }
  if element.id == crc_id {
    guard frame is Some(frame) else {
      raise Invalid(element.offset, "CRC has no enclosing master")
    }
    header_checksum(element, frame.element)
    frame.checksum = Some(element)
  } else if element.id != void_id {
    match rule {
      Some(rule) => {
        if !global && !rule.at_parent(parent) {
          if self.can_end_unknown(rule) {
            return Some(self.close_frame(document))
          }
          raise Invalid(
            element.offset,
            "schema parent mismatch for {rule.name}",
          )
        }
        if !rule_in_version(rule, document.header.doc_version) {
          raise Invalid(
            element.offset,
            "element is not permitted in this DocType version",
          )
        }
        match frame {
          Some(frame) => self.count(frame.counts, rule, element.offset)
          None => {
            if !global && document.root_started {
              raise Invalid(
                element.offset,
                "second root in the same EBML document",
              )
            }
            if global {
              self.count(document.root_counts, rule, element.offset)
            } else {
              document.root_started = true
            }
          }
        }
      }
      None =>
        if frame is None || self.options.reject_unknown {
          raise Invalid(
            element.offset,
            "unknown element outside the accepted schema",
          )
        }
    }
  }
  if self.total == self.options.max_elements {
    raise Limit(element.offset, "EBML element count exceeds scan budget")
  }
  self.total += 1
  if rule is Some(rule) && rule.kind == ElementKind::Master {
    if self.stack.length() == self.options.max_depth {
      raise Limit(element.offset, "EBML nesting exceeds scan budget")
    }
    if element.size == Size::Unknown && !rule.unknown_size {
      raise Invalid(
        element.offset,
        "schema forbids unknown size for {rule.name}",
      )
    }
    let finite_end = element.end_offset()
    self.stack.push({
      element,
      finite_end,
      bound: finite_end.unwrap_or(bound),
      counts: Map([]),
      checksum: None,
    })
    self.cursor = element.payload_offset
    return Some(Open(element, rule))
  }
  self.cursor = known_end(element)
  schema.check_length(
    element.id,
    self.cursor - element.payload_offset,
    element.offset,
  )
  Some(Leaf(element, rule))
}

///|
/// Advance the pull cursor. Errors are terminal, preserving the original
/// failure on subsequent calls even if the error occurred while closing a frame.
pub fn Walker::next(self : Walker) -> ScanEvent? raise EbmlError {
  if self.failure is Some(error) {
    raise error
  }
  let outcome : Result[ScanEvent?, EbmlError] = Ok(self.advance()) catch {
    error => Err(error)
  }
  match outcome {
    Ok(event) => event
    Err(error) => {
      self.failure = Some(error)
      raise error
    }
  }
}
