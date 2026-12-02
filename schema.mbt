///|
/// An element declaration in a document schema. Parent IDs refer to ordinary
/// or scoped global masters in the same schema. The ID bytes retain the VINT marker.
pub(all) struct Rule {
  id : Bytes
  name : String
  parent : Bytes?
  kind : ElementKind
  min_occurs : Int32
  max_occurs : Int32?
  unknown_size : Bool
  recursive : Bool
  since : UInt32
  until : UInt32?
  default_payload : Bytes?
} derive(Eq, Debug)

///|
pub fn Rule::new(
  id : Bytes,
  name : String,
  parent : Bytes?,
  kind : ElementKind,
) -> Rule {
  {
    id,
    name,
    parent,
    kind,
    min_occurs: if parent is None {
      1
    } else {
      0
    },
    max_occurs: Some(1),
    unknown_size: false,
    recursive: false,
    since: 1U,
    until: None,
    default_payload: None,
  }
}

///|
pub fn Rule::at_parent(self : Rule, parent : Bytes?) -> Bool {
  self.parent == parent || (self.recursive && parent == Some(self.id))
}

///|
pub fn Rule::at_version(self : Rule, version : UInt32) -> Bool {
  if version < self.since {
    return false
  }
  match self.until {
    Some(until) => version <= until
    None => true
  }
}

///|
/// A mandatory scalar with a default can be omitted once per parent.
pub fn Rule::allows_count(self : Rule, physical_count : Int32) -> Bool {
  if physical_count < 0 {
    return false
  }
  if self.max_occurs is Some(maximum) && physical_count > maximum {
    return false
  }
  physical_count >= self.min_occurs ||
  (
    self.min_occurs == 1 &&
    physical_count == 0 &&
    self.default_payload is Some(_)
  )
}

///|
pub fn Rule::effective_payload(self : Rule, physical : Bytes) -> Bytes {
  if physical.length() != 0 {
    return physical
  }
  self.default_payload.unwrap_or(physical)
}

///|
/// A document-defined global with a finite size. The scope is an optional
/// ancestor ID plus a range for the number of masters after that ancestor.
/// Without an anchor it counts all ancestors, beginning at document-root level.
pub(all) struct GlobalRule {
  rule : Rule
  anchor : Bytes?
  min_depth : Int32
  max_depth : Int32?
} derive(Eq, Debug)

///|
fn GlobalRule::matches_depth(self : GlobalRule, depth : Int32) -> Bool {
  if depth < self.min_depth {
    return false
  }
  match self.max_depth {
    Some(maximum) => depth <= maximum
    None => true
  }
}

///|
pub fn GlobalRule::at_path(self : GlobalRule, ancestors : Array[Bytes]) -> Bool {
  match self.anchor {
    None => self.matches_depth(ancestors.length())
    Some(anchor) => {
      let mut depth = 0
      for i = ancestors.length() - 1; i >= 0; i = i - 1 {
        if ancestors[i] == anchor && self.matches_depth(depth) {
          return true
        }
        depth += 1
      }
      false
    }
  }
}

///|
pub(all) struct Constraint {
  length : ((UInt64) -> Bool)?
  value : ((PayloadValue) -> Bool)?
}

///|
pub struct Schema {
  root : Rule
  by_id : Map[Bytes, Rule]
  by_parent : Map[Bytes, Array[Rule]]
  rule_list : Array[Rule]
  globals : Map[Bytes, GlobalRule]
  global_list : Array[GlobalRule]
  constraints : Map[Bytes, Constraint]
}

///|
fn schema_error(rule : Rule, problem : String) -> EbmlError {
  Invalid(0UL, "schema rule \{rule.name}: \{problem}")
}

///|
fn ascii_letter_or_digit(unit : Int32) -> Bool {
  (unit >= 0x30 && unit <= 0x39) ||
  (unit >= 0x41 && unit <= 0x5a) ||
  (unit >= 0x61 && unit <= 0x7a)
}

///|
fn check_rule(rule : Rule) -> Unit raise EbmlError {
  let (_, width) = decode_id(rule.id, max_width=rule.id.length())
  if width != rule.id.length() {
    raise schema_error(rule, "identifier contains trailing bytes")
  }
  if rule.id == b"\xEC" || rule.id == b"\xBF" || rule.id == b"\x1A\x45\xDF\xA3" {
    raise schema_error(rule, "identifier belongs to an EBML framing element")
  }
  if rule.name.length() == 0 {
    raise schema_error(rule, "missing element name")
  }
  for i = 0; i < rule.name.length(); i = i + 1 {
    let unit = rule.name[i].to_int()
    if !ascii_letter_or_digit(unit) &&
      (i == 0 || (unit != 0x2d && unit != 0x2e)) {
      raise schema_error(rule, "invalid element name")
    }
  }
  if rule.min_occurs < 0 ||
    (rule.max_occurs is Some(maximum) && maximum < rule.min_occurs) {
    raise schema_error(rule, "invalid occurrence bounds")
  }
  if rule.until is Some(until) && until < rule.since {
    raise schema_error(rule, "invalid document version interval")
  }
  if rule.kind != Master && (rule.unknown_size || rule.recursive) {
    raise schema_error(
      rule, "only masters may allow unknown size or recursive placement",
    )
  }
  if rule.unknown_size && rule.recursive {
    raise schema_error(
      rule, "unknown size and recursive placement cannot be combined",
    )
  }
  if rule.default_payload is Some(default_payload) {
    if rule.kind == Master || rule.min_occurs > 1 {
      raise schema_error(
        rule, "default is incompatible with the kind or occurrence bounds",
      )
    }
    validate_payload(rule.kind, default_payload)
  }
}

///|
fn check_global(declaration : GlobalRule) -> Unit raise EbmlError {
  let rule = declaration.rule
  check_rule(rule)
  if rule.parent is Some(_) || rule.unknown_size || rule.recursive {
    raise schema_error(
      rule, "a scoped global must be a finite, non-recursive declaration with no fixed parent",
    )
  }
  if declaration.min_depth < 0 ||
    (declaration.max_depth is Some(maximum) && maximum < declaration.min_depth) {
    raise schema_error(rule, "invalid global placement depth bounds")
  }
}

///|
/// Compile a schema with its required single root and the framing elements
/// handled by the document reader. Rule IDs in this compiled schema are unique.
pub fn Schema::new(rules : Array[Rule]) -> Schema raise EbmlError {
  Schema::with_globals(rules, [])
}

///|
/// Compile ordinary placement rules and additional scoped global declarations.
pub fn Schema::with_globals(
  rules : Array[Rule],
  globals : Array[GlobalRule],
) -> Schema raise EbmlError {
  let by_id : Map[Bytes, Rule] = Map([])
  let by_parent : Map[Bytes, Array[Rule]] = Map([])
  let global_index : Map[Bytes, GlobalRule] = Map([])
  let mut root : Rule? = None
  for rule in rules {
    check_rule(rule)
    if by_id.contains(rule.id) {
      raise schema_error(rule, "duplicate element identifier")
    }
    by_id[rule.id] = rule
    if rule.parent is None {
      if root is Some(_) {
        raise schema_error(rule, "document type already has a root element")
      }
      if rule.min_occurs != 1 || rule.max_occurs != Some(1) || rule.recursive {
        raise schema_error(rule, "document root must occur exactly once")
      }
      root = Some(rule)
    }
  }
  guard root is Some(root_rule) else {
    raise Invalid(0UL, "schema has no document root element")
  }
  for declaration in globals {
    check_global(declaration)
    let rule = declaration.rule
    if by_id.contains(rule.id) || global_index.contains(rule.id) {
      raise schema_error(rule, "duplicate element identifier")
    }
    if declaration.anchor is Some(anchor) {
      match by_id.get(anchor) {
        Some(owner) if owner.kind == Master => ()
        _ =>
          raise schema_error(
            rule, "global anchor must identify an ordinary master",
          )
      }
    }
    global_index[rule.id] = declaration
  }
  for rule in rules {
    if rule.parent is Some(parent_id) {
      let parent = match by_id.get(parent_id) {
        Some(value) => value
        None => {
          guard global_index.get(parent_id) is Some(global_parent) else {
            raise schema_error(rule, "missing parent declaration")
          }
          global_parent.rule
        }
      }
      if parent.kind != Master {
        raise schema_error(rule, "parent declaration must be a master")
      }
      if rule.unknown_size && !parent.unknown_size {
        raise schema_error(rule, "the parent cannot have unknown size")
      }
      match by_parent.get(parent_id) {
        Some(children) => {
          if children.any(child => child.name == rule.name) {
            raise schema_error(rule, "duplicate sibling name")
          }
          children.push(rule)
        }
        None => by_parent[parent_id] = [rule]
      }
    }
  }

  let reachable = [root_rule]
  for declaration in globals {
    reachable.push(declaration.rule)
  }
  let mut index = 0
  while index < reachable.length() {
    let current = reachable[index]
    if by_parent.get(current.id) is Some(children) {
      for child in children {
        reachable.push(child)
      }
    }
    index += 1
  }
  if reachable.length() != rules.length() + globals.length() {
    raise Invalid(0UL, "schema contains a parent cycle")
  }
  {
    root: root_rule,
    by_id,
    by_parent,
    rule_list: rules.copy(),
    globals: global_index,
    global_list: globals.copy(),
    constraints: Map([]),
  }
}

///|
pub fn Schema::root(self : Schema) -> Rule {
  self.root
}

///|
pub fn Schema::rules(self : Schema) -> Array[Rule] {
  self.rule_list.copy()
}

///|
pub fn Schema::lookup(self : Schema, id : Bytes) -> Rule? {
  self.by_id.get(id)
}

///|
pub fn Schema::global_declaration(self : Schema, id : Bytes) -> GlobalRule? {
  self.globals.get(id)
}

///|
pub fn Schema::global_at(
  self : Schema,
  id : Bytes,
  ancestors : Array[Bytes],
) -> Rule? {
  guard self.globals.get(id) is Some(declaration) &&
    declaration.at_path(ancestors) else {
    return None
  }
  Some(declaration.rule)
}

///|
pub fn Schema::global_children(
  self : Schema,
  ancestors : Array[Bytes],
) -> Array[Rule] {
  self.global_list.filter_map(declaration => {
    if declaration.at_path(ancestors) {
      Some(declaration.rule)
    } else {
      None
    }
  })
}

///|
pub fn Schema::children(self : Schema, parent : Bytes?) -> Array[Rule] {
  guard parent is Some(id) else { return [self.root] }
  let out = match self.by_parent.get(id) {
    Some(children) => children.copy()
    None => []
  }
  if self.by_id.get(id) is Some(rule) && rule.recursive {
    out.push({ ..rule, min_occurs: 0, })
  }
  out
}

///|
pub fn Schema::with_constraints(
  self : Schema,
  definitions : Array[(Bytes, Constraint)],
) -> Schema raise EbmlError {
  let constraints = self.constraints.copy()
  for (code, constraint) in definitions {
    let rule = match self.lookup(code) {
      Some(rule) => rule
      None =>
        match self.global_declaration(code) {
          Some(global) => global.rule
          None => raise Invalid(0UL, "constraint for an undeclared element")
        }
    }
    if constraints.contains(code) {
      raise Invalid(0UL, "duplicate constraint for {rule.name}")
    }
    if constraint.value is Some(predicate) {
      if rule.kind == Master {
        raise Invalid(0UL, "master elements cannot have scalar predicates")
      }
      if rule.default_payload is Some(data) &&
        !predicate(decode_payload(rule.kind, data)) {
        raise Invalid(
          0UL, "default does not satisfy value constraints for {rule.name}",
        )
      }
    }
    constraints[code] = constraint
  }
  { ..self, constraints, }
}

///|
fn Schema::check_length(
  self : Schema,
  code : Bytes,
  length : UInt64,
  offset : UInt64,
) -> Unit raise EbmlError {
  if self.constraints.get(code) is Some(constraint) &&
    constraint.length is Some(predicate) &&
    !predicate(length) {
    raise Invalid(
      offset, "element does not satisfy its schema length constraint",
    )
  }
}

///|
fn Schema::check_value(
  self : Schema,
  code : Bytes,
  value : PayloadValue,
  offset : UInt64,
) -> Unit raise EbmlError {
  if self.constraints.get(code) is Some(constraint) &&
    constraint.value is Some(predicate) &&
    !predicate(value) {
    raise Invalid(
      offset, "element does not satisfy its schema value constraint",
    )
  }
}

///|
fn Schema::has_value_constraint(self : Schema, code : Bytes) -> Bool {
  self.constraints.get(code) is Some(constraint) && constraint.value is Some(_)
}
