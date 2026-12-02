///|
pub(all) struct ImportOptions {
  max_chars : Int32
  max_rules : Int32
  allow_partial : Bool
}

///|
pub fn ImportOptions::default() -> ImportOptions {
  { max_chars: 4 * 1024 * 1024, max_rules: 10_000, allow_partial: false, }
}

///|
pub(all) struct Imported {
  profile : @ebml.Profile
  notes : Array[String]
}

///|
priv struct Place {
  key : String
  parent : String?
  recursive : Bool
  global : (Int32, Int32?)?
}

///|
priv struct Decl {
  rule : @ebml.Rule
  place : Place
  constraint : @ebml.Constraint
  enumeration : Array[@ebml.PayloadValue]
}

///|
fn attribute(node : @xml.NamespaceElement, name : String) -> String? {
  for field in node.attributes {
    if field.name.namespace_uri is None && field.name.local_name == name {
      return Some(field.value)
    }
  }
  None
}

///|
fn required(
  node : @xml.NamespaceElement,
  name : String,
) -> String raise @ebml.EbmlError {
  guard attribute(node, name) is Some(value) && !value.is_empty() else {
    raise @ebml.Invalid(0UL, "missing EBML schema attribute \{name}")
  }
  value
}

///|
fn nonnegative(text : String) -> Int32 raise @ebml.EbmlError {
  let value = @string.parse_int(text[:]) catch {
    _ => raise @ebml.Invalid(0UL, "invalid nonnegative integer \{text}")
  }
  if value < 0 {
    raise @ebml.Invalid(0UL, "negative integer in schema \{text}")
  }
  value
}

///|
fn optional_int(
  node : @xml.NamespaceElement,
  name : String,
) -> Int32? raise @ebml.EbmlError {
  match attribute(node, name) {
    Some(text) => Some(nonnegative(text))
    None => None
  }
}

///|
fn flag(
  node : @xml.NamespaceElement,
  name : String,
) -> Bool raise @ebml.EbmlError {
  match attribute(node, name) {
    Some("1") | Some("true") => true
    None | Some("0") | Some("false") => false
    _ => raise @ebml.Invalid(0UL, "invalid Boolean schema attribute \{name}")
  }
}

///|
fn digits(text : StringView) -> Bytes raise @ebml.EbmlError {
  if text.is_empty() ||
    text.length() % 2 != 0 ||
    text.length() / 2 > @ebml.max_vint_width {
    raise @ebml.Invalid(0UL, "invalid hexadecimal byte count")
  }
  let out = FixedArray::make(text.length() / 2, b'\x00')
  for i in 0..<out.length() {
    let value = @string.parse_uint(text[i * 2:i * 2 + 2], base=16) catch {
      _ => raise @ebml.Invalid(0UL, "malformed hexadecimal octet in schema")
    }
    out[i] = value.to_byte()
  }
  Bytes::makei(out.length(), i => out[i])
}

///|
fn xml_id(text : String) -> Bytes raise @ebml.EbmlError {
  if !text.has_prefix("0x") {
    raise @ebml.Invalid(0UL, "EBML Schema IDs must use the 0x prefix")
  }
  digits(text[2:])
}

///|
fn read_kind(text : String) -> @ebml.ElementKind raise @ebml.EbmlError {
  match text {
    "master" => Master
    "uinteger" => Unsigned
    "integer" => Signed
    "float" => Floating
    "string" => Ascii
    "utf-8" => Utf8
    "date" => Date
    "binary" => Binary
    _ => raise @ebml.Invalid(0UL, "unknown EBML data type \{text}")
  }
}

///|
fn depth_part(text : String) -> (Int32, Int32?) raise @ebml.EbmlError {
  let parts = text.split("-").map(part => part.to_owned()).collect()
  if parts.length() != 2 {
    raise @ebml.Invalid(0UL, "invalid global depth expression")
  }
  let minimum = if parts[0].is_empty() { 0 } else { nonnegative(parts[0]) }
  let maximum = if parts[1].is_empty() {
    None
  } else {
    Some(nonnegative(parts[1]))
  }
  if maximum is Some(value) && (value == 0 || value < minimum) {
    raise @ebml.Invalid(0UL, "invalid global depth ordering")
  }
  (minimum, maximum)
}

///|
fn placement(path : String, name : String) -> Place raise @ebml.EbmlError {
  let parts = path.split("\\").map(part => part.to_owned()).collect()
  if parts.length() < 2 || parts[0] != "" {
    raise @ebml.Invalid(0UL, "element path must be absolute")
  }
  let prefixes : Array[String] = []
  let mut key = ""
  let mut envelope : (Int32, Int32?)? = None
  let mut global_parent : String? = None
  for i in 1..<parts.length() {
    let part = parts[i]
    if part.has_prefix("(") {
      if i + 1 >= parts.length() ||
        !parts[i + 1].has_prefix(")") ||
        envelope is Some(_) {
        raise @ebml.Invalid(0UL, "malformed global placeholder")
      }
      envelope = Some(depth_part(part[1:].to_owned()))
      global_parent = if key == "" { None } else { Some(key) }
    }
    key = key + "\\" + part
    prefixes.push(key)
  }
  let last = parts.last().unwrap()
  let global = if last.has_prefix(")") { envelope } else { None }
  let atom = if global is Some(_) { last[1:].to_owned() } else { last }
  let recursive = atom.has_prefix("+")
  let atom = if recursive { atom[1:].to_owned() } else { atom }
  if atom != name {
    raise @ebml.Invalid(
      0UL,
      "path terminal does not match element name \{name}",
    )
  }
  let parent = if global is Some(_) {
    global_parent
  } else {
    prefixes.get(prefixes.length() - 2)
  }
  { key, parent, recursive, global, }
}

///|
fn report_unsupported(
  notes : Array[String],
  options : ImportOptions,
  detail : String,
) -> Unit raise @ebml.EbmlError {
  if !options.allow_partial {
    raise @ebml.Unsupported(0UL, detail)
  }
  notes.push(detail)
}

///|
fn parse_declaration(
  node : @xml.NamespaceElement,
  notes : Array[String],
  options : ImportOptions,
) -> Decl raise @ebml.EbmlError {
  let name = required(node, "name")
  let kind = read_kind(required(node, "type"))
  let code = xml_id(required(node, "id"))
  let place = placement(required(node, "path"), name)
  if flag(node, "recursive") != place.recursive &&
    attribute(node, "recursive") is Some(_) {
    raise @ebml.Invalid(0UL, "path and recursive flag differ for \{name}")
  }
  if flag(node, "recurring") {
    report_unsupported(
      notes,
      options,
      "identical recurring semantics require DocType interpretation for \{name}",
    )
  }
  let fallback = match attribute(node, "default") {
    None => None
    Some(text) => Some(default_bytes(kind, text))
  }
  let size = match attribute(node, "length") {
    None => None
    Some(text) => Some(make_predicate(text, unsigned_atom))
  }
  let value = match attribute(node, "range") {
    None => None
    Some(text) => Some(numeric_predicate(kind, text))
  }
  let fixed = @ebml.Rule::new(code, name, None, kind)
  let rule = {
    ..fixed,
    min_occurs: optional_int(node, "minOccurs").unwrap_or(0),
    max_occurs: optional_int(node, "maxOccurs"),
    unknown_size: flag(node, "unknownsizeallowed"),
    recursive: place.recursive,
    since: optional_int(node, "minver").unwrap_or(1).reinterpret_as_uint(),
    until: optional_int(node, "maxver").map(value => value.reinterpret_as_uint()),
    default_payload: fallback,
  }
  { rule, place, constraint: { length: size, value, }, enumeration: [], }
}

///|
fn compile(
  doc_type : String,
  version : Int32,
  entries : Array[Decl],
) -> @ebml.Profile raise @ebml.EbmlError {
  let paths : Map[String, Bytes] = Map([])
  for item in entries {
    if paths.contains(item.place.key) {
      raise @ebml.Invalid(0UL, "duplicate EBML schema path \{item.place.key}")
    }
    paths[item.place.key] = item.rule.id
  }
  let rules : Array[@ebml.Rule] = []
  let globals : Array[@ebml.GlobalRule] = []
  let constraints = []
  for item in entries {
    let parent = match item.place.parent {
      Some(key) => {
        guard paths.get(key) is Some(code) else {
          raise @ebml.Invalid(0UL, "unknown schema parent path \{key}")
        }
        Some(code)
      }
      None => None
    }
    if item.place.global is Some((min_depth, max_depth)) {
      globals.push({ rule: item.rule, anchor: parent, min_depth, max_depth, })
    } else {
      rules.push({ ..item.rule, parent, })
    }
    let constraint = if item.enumeration.is_empty() {
      item.constraint
    } else {
      let base = item.constraint.value
      {
        ..item.constraint,
        value: Some(value => {
          let allowed = match base {
            Some(check) => check(value)
            None => true
          }
          allowed &&
          item.enumeration.any(candidate => equal_scalar(candidate, value))
        }),
      }
    }
    if constraint.length is Some(_) || constraint.value is Some(_) {
      constraints.push((item.rule.id, constraint))
    }
  }
  let schema = @ebml.Schema::with_globals(rules, globals).with_constraints(
    constraints,
  )
  { doc_type, read_version: version.to_uint64(), schema, }
}

///|
pub fn import_schema(
  input : String,
  options~ : ImportOptions = ImportOptions::default(),
) -> Imported raise @ebml.EbmlError {
  if options.max_chars <= 0 ||
    options.max_rules <= 0 ||
    input.length() > options.max_chars {
    raise @ebml.Limit(0UL, "XML schema exceeds the input budget")
  }
  let reader = @xml.NamespaceReader::from_string(input)
  let entries : Array[Decl] = []
  let notes : Array[String] = []
  let mut declaration : (String, Int32)? = None
  let mut depth = 0
  let mut restriction_depth = -1
  while true {
    let event = reader.read_event() catch {
      _ =>
        raise @ebml.Invalid(
          0UL,
          "invalid namespace-aware XML schema near line \{reader.line()}",
        )
    }
    match event.kind {
      Eof => break
      DocType(_) =>
        raise @ebml.Unsupported(
          0UL, "DOCTYPE declarations are outside the EBML schema grammar",
        )
      End(_) => {
        depth -= 1
        if depth == restriction_depth {
          restriction_depth = -1
        }
      }
      Start(node) | Empty(node) => {
        if depth == 0 {
          if declaration is Some(_) ||
            node.name.local_name != "EBMLSchema" ||
            node.name.namespace_uri != Some("urn:ietf:rfc:8794") {
            raise @ebml.Invalid(0UL, "expected one RFC 8794 EBMLSchema element")
          }
          let name = required(node, "docType")
          let version = nonnegative(required(node, "version"))
          if version == 0 {
            raise @ebml.Invalid(0UL, "schema version must be positive")
          }
          declaration = Some((name, version))
        } else if node.name.namespace_uri == Some("urn:ietf:rfc:8794") {
          if depth == 1 && node.name.local_name == "element" {
            if entries.length() == options.max_rules {
              raise @ebml.Limit(0UL, "too many schema declarations")
            }
            entries.push(parse_declaration(node, notes, options))
          } else if depth == 2 &&
            node.name.local_name == "restriction" &&
            event.kind is Start(_) {
            restriction_depth = depth
          } else if depth == 3 &&
            restriction_depth == 2 &&
            node.name.local_name == "enum" {
            let decl = entries.last().unwrap()
            let encoded = default_bytes(decl.rule.kind, required(node, "value"))
            let value = @ebml.decode_payload(decl.rule.kind, encoded)
            if decl.enumeration.any(previous => equal_scalar(previous, value)) {
              raise @ebml.Invalid(
                0UL,
                "duplicate enumeration value for \{decl.rule.name}",
              )
            }
            decl.enumeration.push(value)
          } else if depth == 2 && node.name.local_name == "implementation_note" {
            report_unsupported(
              notes, options, "implementation note needs DocType-aware validation",
            )
          }
        }
        if event.kind is Start(_) {
          depth += 1
          if depth > 32 {
            raise @ebml.Limit(0UL, "XML schema nesting exceeds limit")
          }
        }
      }
      _ => ()
    }
  }
  guard declaration is Some((doc_type, version)) && depth == 0 else {
    raise @ebml.Invalid(0UL, "missing or incomplete EBMLSchema")
  }
  { profile: compile(doc_type, version, entries), notes, }
}
