///|
fn observations() -> @ebml.Profile raise @ebml.EbmlError {
  let root = @ebml.id(0x1e8ac421U)
  let label = @ebml.id(0x82U)
  let attachment = @ebml.id(0x83U)
  {
    doc_type: "observation",
    read_version: 1UL,
    schema: @ebml.Schema::new([
      @ebml.Rule::new(root, "Observation", None, Master),
      { ..@ebml.Rule::new(label, "Label", Some(root), Utf8), min_occurs: 1, },
      @ebml.Rule::new(attachment, "Capture", Some(root), Binary),
    ]),
  }
}

///|
fn sample() -> Unit raise @ebml.EbmlError {
  let profile = observations()
  let draft = @ebml.DocumentDraft::new(profile.doc_type)
  let root = profile.schema.root().id
  let label = @ebml.id(0x82U)
  let capture = @ebml.id(0x83U)
  let total = 6UL * 1024UL * 1024UL * 1024UL
  let mut read_bytes = 0
  let generated = @ebml.Source::new(total, (at, count) => {
    read_bytes += count
    Bytes::makei(count, i => ((at + i.to_uint64()) & 0xffUL).to_byte())
  })
  let planned = @ebml.plan_document(draft, profile, [
    @ebml.StreamDraft::master(root, [
      @ebml.StreamDraft::bytes(label, @ebml.encode_utf8("bench capture")),
      @ebml.StreamDraft::bytes(@ebml.void_id, Bytes::make(20, b'\x00')),
      @ebml.StreamDraft::range(capture, generated, 0UL, total),
    ]),
  ])
  let source = planned.view()
  let index = @ebml.Index::build(source, [profile])
  let label_element = index.find_path(0, [root, label][:])[0]
  let capture_element = index.find_path(0, [root, capture][:])[0]
  let capture_range = index.entry(capture_element).unwrap()
  println("document bytes: \{source.length()}")
  println("capture starts at: \{capture_range.element.payload_offset}")
  println("capture bytes fetched while indexing: \{read_bytes}")
  let label_plan = index.plan_checked_edit(
    label_element,
    @ebml.encode_utf8("bench capture 2026"),
  )
  let span = label_plan.writes()[0]
  println(
    "checked title edit span: \{span.offset} + \{span.replacement.length()}",
  )
  let last = source.read_exact(capture_range.end - 1UL, 1)
  println("tail byte: \{last[0].to_int()}")
  println("capture bytes fetched after tail lookup: \{read_bytes}")
}

///|
fn main {
  sample() catch {
    failure => abort(@debug.to_string(failure))
  }
}
