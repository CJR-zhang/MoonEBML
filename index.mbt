///|
/// Position and interpretation of a single element in a completed scan.
/// The range is resolved for both finite and unknown-size elements.
pub(all) struct Entry {
  element : ElementHeader
  end : UInt64
  rule : Rule?
  parent : Int32?
  document : Int32
  checksum : ElementHeader?
} derive(Debug)

///|
pub(all) struct Document {
  header : DocumentHeader
  end : UInt64
  roots : Array[Int32]
  schema : Schema
}

///|
pub struct Index {
  priv source : Source
  priv entries : Array[Entry]
  priv children : Array[Array[Int32]]
  priv documents : Array[Document]
}

///|
priv struct IndexBuilder {
  entries : Array[Entry]
  children : Array[Array[Int32]]
  documents : Array[Document]
  stack : Array[Int32]
  profiles : Map[String, Schema]
  mut header : DocumentHeader?
  mut roots : Array[Int32]
}

///|
fn IndexBuilder::add(
  self : IndexBuilder,
  element : ElementHeader,
  rule : Rule?,
  end : UInt64,
) -> Int32 {
  let index = self.entries.length()
  let parent = self.stack.last()
  self.entries.push({
    element,
    end,
    rule,
    parent,
    document: self.documents.length(),
    checksum: None,
  })
  self.children.push([])
  match parent {
    Some(parent) => self.children[parent].push(index)
    None => self.roots.push(index)
  }
  index
}

///|
fn IndexBuilder::consume(
  self : IndexBuilder,
  event : ScanEvent,
) -> Unit raise EbmlError {
  match event {
    DocumentStart(header) => {
      self.header = Some(header)
      self.roots = []
    }
    Open(element, rule) => {
      let index = self.add(element, Some(rule), element.payload_offset)
      self.stack.push(index)
    }
    Leaf(element, rule) => ignore(self.add(element, rule, known_end(element)))
    Close(element, end, checksum) => {
      guard self.stack.pop() is Some(index) else {
        raise Invalid(element.offset, "index received an unmatched master end")
      }
      let prior = self.entries[index]
      self.entries[index] = { ..prior, end, checksum, }
    }
    DocumentEnd(end) => {
      guard self.header is Some(header) && self.stack.is_empty() else {
        raise Invalid(end, "index received an incomplete document")
      }
      self.documents.push({
        header,
        end,
        roots: self.roots,
        schema: self.profiles[header.doc_type],
      })
      self.header = None
    }
  }
}

///|
/// Retain positional metadata, never the element bodies. The input need not
/// fit in memory. Configure the scanner element limit for the available heap.
pub fn Index::build(
  source : Source,
  profiles : Array[Profile],
  options~ : ScanOptions = ScanOptions::default(),
) -> Index raise EbmlError {
  let walker = Walker::new(source, profiles, options~)
  let builder : IndexBuilder = {
    entries: [],
    children: [],
    documents: [],
    stack: [],
    profiles: Map(profiles.map(profile => (profile.doc_type, profile.schema))),
    header: None,
    roots: [],
  }
  while walker.next() is Some(event) {
    builder.consume(event)
  }
  if builder.documents.is_empty() {
    raise Invalid(0UL, "no EBML document in source")
  }
  {
    source,
    entries: builder.entries,
    children: builder.children,
    documents: builder.documents,
  }
}

///|
pub fn Index::element_count(self : Index) -> Int32 {
  self.entries.length()
}

///|
pub fn Index::document_count(self : Index) -> Int32 {
  self.documents.length()
}

///|
pub fn Index::entry(self : Index, index : Int32) -> Entry? {
  self.entries.get(index)
}

///|
pub fn Index::document(self : Index, index : Int32) -> Document? {
  self.documents.get(index).map(doc => { ..doc, roots: doc.roots.copy(), })
}

///|
pub fn Index::children(self : Index, index : Int32) -> Array[Int32] {
  self.children.get(index).map(children => children.copy()).unwrap_or([])
}

///|
pub fn Index::ancestors(self : Index, index : Int32) -> Array[Int32] {
  let chain : Array[Int32] = []
  let mut cursor = self.entries.get(index).bind(entry => entry.parent)
  while cursor is Some(parent) {
    chain.push(parent)
    cursor = self.entries[parent].parent
  }
  chain.rev()
}

///|
/// Query by absolute path of Element IDs, returning every repeated match in
/// document order. An empty path returns the document-level element list.
pub fn Index::find_path(
  self : Index,
  document : Int32,
  path : ArrayView[Bytes],
) -> Array[Int32] {
  guard self.documents.get(document) is Some(doc) else { return [] }
  if path.is_empty() {
    return doc.roots.copy()
  }
  let mut siblings = doc.roots
  for depth = 0; depth < path.length(); depth = depth + 1 {
    let matches : Array[Int32] = []
    for index in siblings {
      if self.entries[index].element.id == path[depth] {
        if depth + 1 == path.length() {
          matches.push(index)
        } else {
          matches.append(self.children[index])
        }
      }
    }
    siblings = matches
    if siblings.is_empty() {
      break
    }
  }
  siblings
}

///|
/// Find the deepest indexed element whose encoded extent contains a byte.
/// The envelope header bytes are exposed through the document metadata.
pub fn Index::at_offset(
  self : Index,
  document : Int32,
  offset : UInt64,
) -> Int32? {
  guard self.documents.get(document) is Some(doc) else { return None }
  let mut siblings = doc.roots
  let mut result = None
  while !siblings.is_empty() {
    let mut lo = 0
    let mut hi = siblings.length()
    while lo < hi {
      let middle = lo + (hi - lo) / 2
      if self.entries[siblings[middle]].element.offset <= offset {
        lo = middle + 1
      } else {
        hi = middle
      }
    }
    if lo == 0 {
      break
    }
    let index = siblings[lo - 1]
    if offset >= self.entries[index].end {
      break
    }
    result = Some(index)
    siblings = self.children[index]
  }
  result
}

///|
fn Index::require(self : Index, index : Int32) -> Entry raise EbmlError {
  guard self.entries.get(index) is Some(entry) else {
    raise Invalid(0UL, "invalid index entry number")
  }
  entry
}

///|
pub fn Index::read_payload(
  self : Index,
  index : Int32,
  max_bytes~ : Int32 = 1024 * 1024,
) -> Bytes raise EbmlError {
  let entry = self.require(index)
  let length = entry.end - entry.element.payload_offset
  if max_bytes < 0 || length > max_bytes.to_uint64() {
    raise Limit(
      entry.element.payload_offset,
      "indexed payload exceeds read budget",
    )
  }
  self.source.read_exact(entry.element.payload_offset, length.to_int())
}

///|
pub fn Index::read_value(
  self : Index,
  index : Int32,
  max_bytes~ : Int32 = 1024 * 1024,
) -> PayloadValue raise EbmlError {
  let entry = self.require(index)
  let kind = entry.rule.map(rule => rule.kind).unwrap_or(ElementKind::Binary)
  if kind == ElementKind::Master {
    raise Invalid(entry.element.offset, "use the index to inspect a master")
  }
  let data = self.read_payload(index, max_bytes~)
  let effective = match entry.rule {
    Some(rule) => rule.effective_payload(data)
    None => data
  }
  decode_payload(kind, effective) catch {
    error => raise at_wire_offset(error, entry.element.payload_offset)
  }
}

///|
/// Report a stored or schema-defaulted direct child. A physically absent
/// defaulted child returns a value without fabricating a location in the file.
pub fn Index::read_child(
  self : Index,
  parent : Int32,
  rule : Rule,
  max_bytes~ : Int32 = 1024 * 1024,
) -> PayloadValue? raise EbmlError {
  let entry = self.require(parent)
  if !rule.at_parent(Some(entry.element.id)) {
    raise Invalid(entry.element.offset, "requested rule is not a direct child")
  }
  for index in self.children[parent] {
    if self.entries[index].element.id == rule.id {
      return Some(self.read_value(index, max_bytes~))
    }
  }
  match rule.default_payload {
    None => None
    Some(data) => Some(decode_payload(rule.kind, data))
  }
}
