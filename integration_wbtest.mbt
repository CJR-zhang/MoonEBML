///|
fn lab_profile() -> Profile raise EbmlError {
  let root = id(0x1e8ac421U)
  let series = id(0x81U)
  let name = id(0x82U)
  let value = id(0x83U)
  let tail = id(0x84U)
  {
    doc_type: "observation",
    read_version: 2UL,
    schema: Schema::new([
      { ..Rule::new(root, "Observation", None, Master), unknown_size: true, },
      {
        ..Rule::new(series, "Series", Some(root), Master),
        unknown_size: true,
        max_occurs: None,
      },
      { ..Rule::new(name, "Name", Some(series), Utf8), min_occurs: 1, },
      { ..Rule::new(value, "Value", Some(series), Signed), max_occurs: None, },
      Rule::new(tail, "Tail", Some(root), Binary),
    ]),
  }
}

///|
fn lab_file(
  checksum~ : Bool = false,
  unknown~ : Bool = true,
) -> Bytes raise EbmlError {
  let profile = lab_profile()
  let draft = { ..DocumentDraft::new(profile.doc_type), checksum, }
  encode_document(draft, profile, [
    ElementDraft::master(
      profile.schema.root().id,
      [
        ElementDraft::master(
          id(0x81U),
          [
            ElementDraft::leaf(id(0x82U), b"temp"),
            ElementDraft::leaf(void_id, Bytes::make(32, b'\x00')),
            ElementDraft::leaf(id(0x83U), b"\xff\xef"),
          ],
          unknown_size=unknown,
          checksum~,
        ),
        ElementDraft::master(
          id(0x81U),
          [
            ElementDraft::leaf(id(0x82U), b"voltage"),
            ElementDraft::leaf(id(0x83U), b"\x19"),
          ],
          unknown_size=unknown,
        ),
        ElementDraft::leaf(id(0x84U), b"footer"),
      ],
      unknown_size=unknown,
      checksum~,
    ),
  ])
}

///|
test "adjacent unknown masters close only at matching schema boundaries" {
  let profile = lab_profile()
  let data = lab_file()
  let index = Index::build(Source::from_bytes(data), [profile])
  let root = profile.schema.root().id
  let series = index.find_path(0, [root, id(0x81U)][:])
  let names = index.find_path(0, [root, id(0x81U), id(0x82U)][:])
  @debug.assert_eq(series.length(), 2)
  @debug.assert_eq(index.read_value(names[0]) is Utf8Value("temp"), true)
  @debug.assert_eq(index.read_value(names[1]) is Utf8Value("voltage"), true)
  let first = index.require(series[0])
  @debug.assert_eq(first.end, index.require(series[1]).element.offset)
  @debug.assert_eq(index.ancestors(names[0]), [0, series[0]])
  @debug.assert_eq(index.at_offset(0, first.end), Some(series[1]))
}

///|
test "CRC including nested children detects external byte corruption" {
  let profile = lab_profile()
  let bytes = lab_file(checksum=true)
  let index = Index::build(Source::from_bytes(bytes), [profile])
  @debug.assert_eq(index.verify().checked_checksums, 3)
  let corrupted = Bytes::makei(bytes.length(), i => {
    if i == bytes.length() - 1 {
      b'Z'
    } else {
      bytes[i]
    }
  })
  let modified = Index::build(Source::from_bytes(corrupted), [profile])
  let failure : Result[VerifyReport, EbmlError] = Ok(modified.verify()) catch {
    error => Err(error)
  }
  @debug.assert_eq(failure is Err(Invalid(_, "CRC-32 mismatch")), true)
}

///|
test "Void edit changes a leaf but preserves later sibling offsets and file size" {
  let profile = lab_profile()
  let initial = lab_file()
  let bytes = FixedArray::makei(initial.length(), i => initial[i])
  let source = Source::new(initial.length().to_uint64(), (at, n) => {
    Bytes::makei(n, i => bytes[at.to_int() + i])
  })
  let index = Index::build(source, [profile])
  let path = [profile.schema.root().id, id(0x81U)]
  let before = index.find_path(0, path[:])
  let name = index.children(before[0])[0]
  let plan = index.plan_edit(name, b"ambient-temperature")
  plan.apply(source, (at, data) => {
    for i = 0; i < data.length(); i = i + 1 {
      bytes[at.to_int() + i] = data[i]
    }
  })
  let refreshed = Index::build(source, [profile])
  let after = refreshed.find_path(0, path[:])
  @debug.assert_eq(
    index.require(before[1]).element.offset,
    refreshed.require(after[1]).element.offset,
  )
  @debug.assert_eq(
    refreshed.read_value(refreshed.children(after[0])[0])
    is Utf8Value("ambient-temperature"),
    true,
  )
  let stale : Result[Unit, EbmlError] = Ok(plan.verify_before(source)) catch {
    error => Err(error)
  }
  @debug.assert_eq(stale is Err(Invalid(_, _)), true)
}

///|
test "scanner reads only framing from a logical input over four GiB" {
  let profile = lab_profile()
  let draft = DocumentDraft::new(profile.doc_type)
  let envelope = encode_element(draft.envelope())
  let root = profile.schema.root().id
  let blob_len = 5UL * 1024UL * 1024UL * 1024UL
  let size = encode_size(Known(blob_len))
  let prefix = envelope +
    root +
    encode_size(Unknown, width=8) +
    id(0x84U) +
    size
  let boundary = prefix.length().to_uint64()
  let total = boundary + blob_len
  let mut bytes_read = 0
  let source = Source::new(total, (at, count) => {
    if at + count.to_uint64() > boundary {
      raise Invalid(at, "unexpected payload read")
    }
    bytes_read += count
    prefix[at.to_int():at.to_int() + count].to_owned()
  })
  let index = Index::build(source, [profile])
  let matches = index.find_path(0, [root, id(0x84U)][:])
  @debug.assert_eq(index.require(matches[0]).end, total)
  @debug.assert_eq(index.at_offset(0, total - 1UL), Some(matches[0]))
  @debug.assert_eq(bytes_read < 200, true)
}

///|
test "concatenated streams work with distinct envelope width settings" {
  let profile = lab_profile()
  let a = lab_file()
  let b = lab_file(unknown=false)
  let index = Index::build(Source::from_bytes(a + b), [profile])
  @debug.assert_eq(index.document_count(), 2)
  @debug.assert_eq(index.document(0).unwrap().end, a.length().to_uint64())
  @debug.assert_eq(
    index.document(1).unwrap().header.element.offset,
    a.length().to_uint64(),
  )
}

///|
test "reader rejects child overrun and terminal cursor repeats original failure" {
  let profile = lab_profile()
  let envelope = encode_element(DocumentDraft::new(profile.doc_type).envelope())
  let body = profile.schema.root().id + b"\x82\x84\x85"
  let walker = Walker::new(Source::from_bytes(envelope + body), [profile])
  ignore(walker.next())
  ignore(walker.next())
  for _ in 0..<2 {
    let result : Result[ScanEvent?, EbmlError] = Ok(walker.next()) catch {
      error => Err(error)
    }
    @debug.assert_eq(
      result is Err(Invalid(_, "element extends beyond its parent")),
      true,
    )
  }
}

///|
test "CRC-aware edit rewrites inner then outer checksums and preserves end offsets" {
  let profile = lab_profile()
  let initial = lab_file(checksum=true)
  let bytes = FixedArray::makei(initial.length(), i => initial[i])
  let source = Source::new(initial.length().to_uint64(), (at, n) => {
    Bytes::makei(n, i => bytes[at.to_int() + i])
  })
  let index = Index::build(source, [profile])
  let root = profile.schema.root().id
  let name = index.find_path(0, [root, id(0x81U), id(0x82U)][:])[0]
  let tail = index.find_path(0, [root, id(0x84U)][:])[0]
  let plan = index.plan_checked_edit(
    name,
    b"new label in a checked container",
    block_bytes=3,
  )
  @debug.assert_eq(plan.writes().length(), 3)
  let tail_end = index.require(tail).end
  bytes[tail_end.to_int() - 1] = b'Q'
  let stale : Result[Unit, EbmlError] = Ok(plan.verify_before(source)) catch {
    error => Err(error)
  }
  @debug.assert_eq(
    stale is Err(Invalid(_, "checksum scope changed after edit planning")),
    true,
  )
  bytes[tail_end.to_int() - 1] = initial[tail_end.to_int() - 1]
  plan.apply(source, writes => {
    for span in writes {
      for i in 0..<span.replacement.length() {
        bytes[span.offset.to_int() + i] = span.replacement[i]
      }
    }
  })
  let updated = Index::build(source, [profile])
  @debug.assert_eq(updated.verify().checked_checksums, 3)
  let new_tail = updated.find_path(0, [root, id(0x84U)][:])[0]
  @debug.assert_eq(
    updated.require(new_tail).element.offset,
    index.require(tail).element.offset,
  )
  let new_name = updated.find_path(0, [root, id(0x81U), id(0x82U)][:])[0]
  @debug.assert_eq(
    updated.read_value(new_name)
    is Utf8Value("new label in a checked container"),
    true,
  )
}

///|
test "range plan validates multi-GiB virtual output without materializing payload" {
  let profile = lab_profile()
  let root = profile.schema.root().id
  let n = 6UL * 1024UL * 1024UL * 1024UL
  let mut reads = 0
  let payload = Source::new(n, (at, count) => {
    reads += count
    Bytes::makei(count, i => ((at + i.to_uint64()) & 0xffUL).to_byte())
  })
  let plan = plan_document(DocumentDraft::new(profile.doc_type), profile, [
    StreamDraft::master(root, [StreamDraft::range(id(0x84U), payload, 0UL, n)]),
  ])
  @debug.assert_eq(reads, 0)
  @debug.assert_eq(
    plan.view().read_exact(plan.length() - 3UL, 3),
    b"\xfd\xfe\xff",
  )
  @debug.assert_eq(reads, 3)
  let scanned = Index::build(plan.view(), [profile])
  let leaf = scanned.find_path(0, [root, id(0x84U)][:])[0]
  @debug.assert_eq(scanned.require(leaf).end, plan.length())
}

///|
test "streaming writer uses bounded monotonic emissions and matches memory output" {
  let profile = lab_profile()
  let data = b"long enough to cross multiple chunks"
  let root = profile.schema.root().id
  let header = { ..DocumentDraft::new(profile.doc_type), checksum: true, }
  let output = plan_document(
    header,
    profile,
    [
      StreamDraft::master(
        root,
        [
          StreamDraft::range(
            id(0x84U),
            Source::from_bytes(data),
            0UL,
            data.length().to_uint64(),
          ),
        ],
        checksum=true,
      ),
    ],
    limits={ ..StreamLimits::default(), block_bytes: 3, },
  )
  let expected = encode_document(header, profile, [
    ElementDraft::master(
      root,
      [ElementDraft::leaf(id(0x84U), data)],
      checksum=true,
    ),
  ])
  let combined = FixedArray::make(output.length().to_int(), b'\x00')
  let mut next = 0UL
  output.emit((at, chunk) => {
    if at != next || chunk.length() > 3 {
      raise Invalid(at, "nonmonotonic or oversized emission")
    }
    for i in 0..<chunk.length() {
      combined[at.to_int() + i] = chunk[i]
    }
    next += chunk.length().to_uint64()
  })
  @debug.assert_eq(next, output.length())
  @debug.assert_eq(Bytes::makei(combined.length(), i => combined[i]), expected)
  @debug.assert_eq(output.view().read_exact(0UL, expected.length()), expected)
}

///|
test "every proper prefix of a finite document fails without panic" {
  let profile = lab_profile()
  let data = lab_file(unknown=false)
  for cutoff in 0..<data.length() {
    let partial = Source::from_bytes(data[:cutoff].to_owned())
    let outcome : Result[Index, EbmlError] = Ok(
      Index::build(partial, [profile]),
    ) catch {
      error => Err(error)
    }
    @debug.assert_eq(outcome is Err(_), true)
  }
}

///|
test "limits reject excessive element count, depth, and checksum work" {
  let profile = lab_profile()
  let source = Source::from_bytes(lab_file(checksum=true))
  let low_count = { ..ScanOptions::default(), max_elements: 2, }
  let shallow = { ..ScanOptions::default(), max_depth: 1, }
  for scan in [low_count, shallow] {
    let outcome : Result[Index, EbmlError] = Ok(
      Index::build(source, [profile], options=scan),
    ) catch {
      error => Err(error)
    }
    @debug.assert_eq(outcome is Err(Limit(_, _)), true)
  }
  let index = Index::build(source, [profile])
  let low_crc = { ..VerifyOptions::default(), max_checksum_bytes: 1UL, }
  let outcome : Result[VerifyReport, EbmlError] = Ok(
    index.verify(options=low_crc),
  ) catch {
    error => Err(error)
  }
  @debug.assert_eq(outcome is Err(Limit(_, _)), true)
}
