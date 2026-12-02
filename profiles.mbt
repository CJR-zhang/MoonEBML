///|
priv struct StructuralRules {
  rules : Array[Rule]
}

///|
fn StructuralRules::master(
  self : StructuralRules,
  code : UInt32,
  name : String,
  parent : UInt32?,
  repeated~ : Bool = false,
  unknown_size~ : Bool = false,
  recursive~ : Bool = false,
  required~ : Bool = false,
) -> Unit {
  let base = Rule::new(id(code), name, parent.map(id), ElementKind::Master)
  self.rules.push({
    ..base,
    min_occurs: if required || parent is None {
      1
    } else {
      0
    },
    max_occurs: if repeated {
      None
    } else {
      Some(1)
    },
    unknown_size,
    recursive,
  })
}

///|
fn StructuralRules::fields(
  self : StructuralRules,
  parent : UInt32,
  fields : Array[(UInt32, String, ElementKind)],
) -> Unit {
  for (code, name, kind) in fields {
    self.rules.push(Rule::new(id(code), name, Some(id(parent)), kind))
  }
}

///|
fn StructuralRules::seek_and_info(
  self : StructuralRules,
  segment : UInt32,
) -> Unit {
  let seek_head = 0x114d9b74U
  let seek = 0x4dbbU
  self.master(seek_head, "SeekHead", Some(segment), repeated=true)
  self.master(seek, "Seek", Some(seek_head), repeated=true)
  self.fields(seek, [
    (0x53abU, "SeekID", Binary),
    (0x53acU, "SeekPosition", Unsigned),
  ])
  let info = 0x1549a966U
  self.master(info, "Info", Some(segment), required=true)
  self.fields(info, [
    (0x73a4U, "SegmentUUID", Binary),
    (0x7384U, "SegmentFilename", Utf8),
    (0x3cb923U, "PrevUUID", Binary),
    (0x3eb923U, "NextUUID", Binary),
    (0x4489U, "Duration", Floating),
    (0x4461U, "DateUTC", Date),
    (0x7ba9U, "Title", Utf8),
    (0x4d80U, "MuxingApp", Utf8),
    (0x5741U, "WritingApp", Utf8),
  ])
  let timestamp_scale = Rule::new(
    id(0x2ad7b1U),
    "TimestampScale",
    Some(id(info)),
    Unsigned,
  )
  self.rules.push({
    ..timestamp_scale,
    min_occurs: 1,
    default_payload: Some(b"\x0f\x42\x40"),
  })
}

///|
fn StructuralRules::track_fields(
  self : StructuralRules,
  segment : UInt32,
) -> Unit {
  let tracks = 0x1654ae6bU
  let track = 0xaeU
  let video = 0xe0U
  let audio = 0xe1U
  self.master(tracks, "Tracks", Some(segment))
  self.master(track, "TrackEntry", Some(tracks), repeated=true)
  self.fields(track, [
    (0xd7U, "TrackNumber", Unsigned),
    (0x73c5U, "TrackUID", Unsigned),
    (0x83U, "TrackType", Unsigned),
    (0xb9U, "FlagEnabled", Unsigned),
    (0x88U, "FlagDefault", Unsigned),
    (0x55aaU, "FlagForced", Unsigned),
    (0x9cU, "FlagLacing", Unsigned),
    (0x23e383U, "DefaultDuration", Unsigned),
    (0x536eU, "Name", Utf8),
    (0x22b59cU, "Language", Ascii),
    (0x22b59dU, "LanguageBCP47", Ascii),
    (0x86U, "CodecID", Ascii),
    (0x63a2U, "CodecPrivate", Binary),
    (0x258688U, "CodecName", Utf8),
    (0x56aaU, "CodecDelay", Unsigned),
    (0x56bbU, "SeekPreRoll", Unsigned),
  ])
  self.master(video, "Video", Some(track))
  self.fields(video, [
    (0x9aU, "FlagInterlaced", Unsigned),
    (0xb0U, "PixelWidth", Unsigned),
    (0xbaU, "PixelHeight", Unsigned),
    (0x54b0U, "DisplayWidth", Unsigned),
    (0x54baU, "DisplayHeight", Unsigned),
    (0x53b8U, "StereoMode", Unsigned),
  ])
  self.master(audio, "Audio", Some(track))
  self.fields(audio, [
    (0xb5U, "SamplingFrequency", Floating),
    (0x78b5U, "OutputSamplingFrequency", Floating),
    (0x9fU, "Channels", Unsigned),
    (0x6264U, "BitDepth", Unsigned),
  ])
}

///|
fn StructuralRules::media_layout(
  self : StructuralRules,
  segment : UInt32,
) -> Unit {
  let cluster = 0x1f43b675U
  let group = 0xa0U
  self.master(
    cluster,
    "Cluster",
    Some(segment),
    repeated=true,
    unknown_size=true,
  )
  self.fields(cluster, [
    (0xe7U, "Timestamp", Unsigned),
    (0xa7U, "Position", Unsigned),
    (0xabU, "PrevSize", Unsigned),
  ])
  self.rules.push({
    ..Rule::new(id(0xa3U), "SimpleBlock", Some(id(cluster)), Binary),
    max_occurs: None,
  })
  self.master(group, "BlockGroup", Some(cluster), repeated=true)
  self.fields(group, [
    (0xa1U, "Block", Binary),
    (0x9bU, "BlockDuration", Unsigned),
    (0x75a2U, "DiscardPadding", Signed),
  ])
  self.rules.push({
    ..Rule::new(id(0xfbU), "ReferenceBlock", Some(id(group)), Signed),
    max_occurs: None,
  })
  let cues = 0x1c53bb6bU
  let cue_point = 0xbbU
  let track_positions = 0xb7U
  self.master(cues, "Cues", Some(segment))
  self.master(cue_point, "CuePoint", Some(cues), repeated=true)
  self.fields(cue_point, [(0xb3U, "CueTime", Unsigned)])
  self.master(
    track_positions,
    "CueTrackPositions",
    Some(cue_point),
    repeated=true,
  )
  self.fields(track_positions, [
    (0xf7U, "CueTrack", Unsigned),
    (0xf1U, "CueClusterPosition", Unsigned),
    (0xf0U, "CueRelativePosition", Unsigned),
    (0xb2U, "CueDuration", Unsigned),
    (0x5378U, "CueBlockNumber", Unsigned),
  ])
}

///|
fn StructuralRules::metadata(self : StructuralRules, segment : UInt32) -> Unit {
  let attachments = 0x1941a469U
  let attached_file = 0x61a7U
  self.master(attachments, "Attachments", Some(segment))
  self.master(attached_file, "AttachedFile", Some(attachments), repeated=true)
  self.fields(attached_file, [
    (0x467eU, "FileDescription", Utf8),
    (0x466eU, "FileName", Utf8),
    (0x4660U, "FileMediaType", Ascii),
    (0x465cU, "FileData", Binary),
    (0x46aeU, "FileUID", Unsigned),
  ])
  let chapters = 0x1043a770U
  let edition = 0x45b9U
  let atom = 0xb6U
  let display = 0x80U
  self.master(chapters, "Chapters", Some(segment))
  self.master(edition, "EditionEntry", Some(chapters), repeated=true)
  self.master(atom, "ChapterAtom", Some(edition), repeated=true, recursive=true)
  self.fields(atom, [
    (0x73c4U, "ChapterUID", Unsigned),
    (0x91U, "ChapterTimeStart", Unsigned),
    (0x92U, "ChapterTimeEnd", Unsigned),
    (0x98U, "ChapterFlagHidden", Unsigned),
    (0x4598U, "ChapterFlagEnabled", Unsigned),
  ])
  self.master(display, "ChapterDisplay", Some(atom), repeated=true)
  self.fields(display, [(0x85U, "ChapString", Utf8)])
  self.rules.push({
    ..Rule::new(id(0x437cU), "ChapLanguage", Some(id(display)), Ascii),
    max_occurs: None,
  })
  let tags = 0x1254c367U
  let tag = 0x7373U
  let targets = 0x63c0U
  let simple = 0x67c8U
  self.master(tags, "Tags", Some(segment))
  self.master(tag, "Tag", Some(tags), repeated=true)
  self.master(targets, "Targets", Some(tag))
  self.master(simple, "SimpleTag", Some(tag), repeated=true, recursive=true)
  self.fields(simple, [
    (0x45a3U, "TagName", Utf8),
    (0x447aU, "TagLanguage", Ascii),
    (0x4484U, "TagDefault", Unsigned),
    (0x4487U, "TagString", Utf8),
    (0x4485U, "TagBinary", Binary),
  ])
}

///|
/// Structural profile for inspecting common sections of RFC 9559 containers.
/// Unknown finite elements are retained as opaque ranges by default.
pub fn matroska_structure() -> Schema raise EbmlError {
  let segment = 0x18538067U
  let builder : StructuralRules = { rules: [], }
  builder.master(segment, "Segment", None, unknown_size=true)
  builder.seek_and_info(segment)
  builder.track_fields(segment)
  builder.media_layout(segment)
  builder.metadata(segment)
  Schema::new(builder.rules)
}

///|
pub fn media_profiles() -> Array[Profile] raise EbmlError {
  let schema = matroska_structure()
  [
    { doc_type: "matroska", read_version: 4UL, schema, },
    { doc_type: "webm", read_version: 4UL, schema, },
  ]
}
