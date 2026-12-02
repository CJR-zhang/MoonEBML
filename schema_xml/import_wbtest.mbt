///|
let example_schema : String =
  #| <EBMLSchema xmlns="urn:ietf:rfc:8794" docType="lab" version="1">
  #|   <element name="Record" id="0x1E8AC421" path="\Record" type="master" minOccurs="1" maxOccurs="1"/>
  #|   <element name="Measurement" id="0x82" path="\Record\Measurement" type="uinteger" range="1-9" length="1" minOccurs="1" maxOccurs="1"/>
  #|   <element name="Quality" id="0x83" path="\Record\Quality" type="float" range=">=0x1p-2,&lt;=0x1p+0" default="0x1p-1" minOccurs="1"/>
  #|   <element name="Label" id="0x84" path="\Record\(1-2\)Label" type="utf-8"/>
  #| </EBMLSchema>

///|
test "RFC XML loads a scoped default and numeric constraints used by verification" {
  let imported = import_schema(example_schema)
  let profile = imported.profile
  let root = profile.schema.root().id
  @debug.assert_eq(profile.doc_type, "lab")
  @debug.assert_eq(imported.notes.length(), 0)
  @debug.assert_eq(
    profile.schema.global_at(@ebml.id(0x84U), [root]) is None,
    true,
  )
  let header = @ebml.DocumentDraft::new("lab")
  let draft = @ebml.ElementDraft::master(root, [
    @ebml.ElementDraft::leaf(@ebml.id(0x82U), b"\x08"),
  ])
  let data = @ebml.encode_document(header, profile, [draft])
  let index = @ebml.Index::build(@ebml.Source::from_bytes(data), [profile])
  let default_rule = profile.schema.lookup(@ebml.id(0x83U)).unwrap()
  @debug.assert_eq(
    index.read_child(0, default_rule) is Some(@ebml.FloatValue(0.5)),
    true,
  )
  let malformed = @ebml.ElementDraft::master(root, [
    @ebml.ElementDraft::leaf(@ebml.id(0x82U), b"\x0a"),
  ])
  let result : Result[Bytes, @ebml.EbmlError] = Ok(
    @ebml.encode_document(header, profile, [malformed]),
  ) catch {
    error => Err(error)
  }
  @debug.assert_eq(
    result
    is Err(
      @ebml.Invalid(_, "element does not satisfy its schema value constraint")
    ),
    true,
  )
}

///|
test "XML declaration errors are distinguishable from supporting a partial schema" {
  let extra = example_schema.replace_all(
    old="maxOccurs=\"1\"/>",
    new="maxOccurs=\"1\"><implementation_note note_attribute=\"minOccurs\">Depends on external metadata</implementation_note></element>",
  )
  let strict : Result[Imported, @ebml.EbmlError] = Ok(import_schema(extra)) catch {
    error => Err(error)
  }
  @debug.assert_eq(strict is Err(@ebml.Unsupported(_, _)), true)
  let partial = import_schema(extra, options={
    ..ImportOptions::default(),
    allow_partial: true,
  })
  @debug.assert_eq(partial.notes.is_empty(), false)
}

///|
test "enumerations narrow declared values and calendar defaults map to epoch" {
  let text = example_schema
    .replace_all(
      old="range=\"1-9\" length=\"1\" minOccurs=\"1\" maxOccurs=\"1\"/>",
      new="range=\"1-9\" length=\"1\" minOccurs=\"1\" maxOccurs=\"1\"><restriction><enum value=\"8\"/></restriction></element>",
    )
    .replace_all(
      old="</EBMLSchema>",
      new="<element name=\"Recorded\" id=\"0x85\" path=\"\\Record\\Recorded\" type=\"date\" minOccurs=\"1\" default=\"2001-01-01T08:00:00.000000001+08:00\"/></EBMLSchema>",
    )
  let profile = import_schema(text).profile
  let code = profile.schema.root().id
  let valid = @ebml.ElementDraft::master(code, [
    @ebml.ElementDraft::leaf(@ebml.id(0x82U), b"\x08"),
  ])
  let header = @ebml.DocumentDraft::new("lab")
  let data = @ebml.encode_document(header, profile, [valid])
  let index = @ebml.Index::build(@ebml.Source::from_bytes(data), [profile])
  let recorded = profile.schema.lookup(@ebml.id(0x85U)).unwrap()
  @debug.assert_eq(
    index.read_child(0, recorded) is Some(@ebml.DateValue(1L)),
    true,
  )
  let outside = @ebml.ElementDraft::master(code, [
    @ebml.ElementDraft::leaf(@ebml.id(0x82U), b"\x07"),
  ])
  let failure : Result[Bytes, @ebml.EbmlError] = Ok(
    @ebml.encode_document(header, profile, [outside]),
  ) catch {
    error => Err(error)
  }
  @debug.assert_eq(failure is Err(@ebml.Invalid(_, _)), true)
}
