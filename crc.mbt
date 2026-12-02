///|
let ebml_crc32_table : FixedArray[UInt32] = FixedArray::makei(256, index => {
  let mut word = index.reinterpret_as_uint()
  for _ in 0..<8 {
    word = if (word & 1U) != 0U { (word >> 1) ^ 0xedb88320U } else { word >> 1 }
  }
  word
})

///|
/// Rolling IEEE CRC-32 with the RFC 8794 initial value and final complement.
pub struct Crc32 {
  priv state : UInt32
}

///|
pub fn Crc32::new() -> Crc32 {
  { state: 0xffffffffU, }
}

///|
fn crc32_byte(state : UInt32, value : Byte) -> UInt32 {
  let index = ((state ^ value.to_uint()) & 0xffU).reinterpret_as_int()
  (state >> 8) ^ ebml_crc32_table[index]
}

///|
pub fn Crc32::update(self : Crc32, data : BytesView) -> Crc32 {
  let mut state = self.state
  for byte in data {
    state = crc32_byte(state, byte)
  }
  { state, }
}

///|
pub fn Crc32::value(self : Crc32) -> UInt32 {
  self.state ^ 0xffffffffU
}

///|
pub fn crc32(data : BytesView) -> UInt32 {
  Crc32::new().update(data).value()
}

///|
pub fn encode_crc32(value : UInt32) -> Bytes {
  Bytes::makei(4, i => (value >> (8 * i)).to_byte())
}

///|
pub fn decode_crc32(
  data : BytesView,
  offset~ : UInt64 = 0UL,
) -> UInt32 raise EbmlError {
  guard data.length() == 4 else {
    raise Invalid(offset, "CRC-32 payload must be four octets")
  }
  let mut value = 0U
  for i in 0..<4 {
    value = value | (data[i].to_uint() << (8 * i))
  }
  value
}

///|
/// Read and hash the selected stored bytes, retaining only one read block.
pub fn crc32_source(
  source : Source,
  offset : UInt64,
  length : UInt64,
  block_bytes~ : Int32 = 65536,
) -> UInt32 raise EbmlError {
  guard block_bytes > 0 && block_bytes <= 16 * 1024 * 1024 else {
    raise Limit(offset, "CRC block size is outside the supported range")
  }
  let end = source.length()
  guard offset <= end && length <= end - offset else {
    raise Invalid(offset, "CRC range extends beyond the source")
  }
  let mut remaining = length
  let mut position = offset
  let mut crc = Crc32::new()
  while remaining != 0UL {
    let count = if remaining < block_bytes.to_uint64() {
      remaining.to_int()
    } else {
      block_bytes
    }
    crc = crc.update(source.read_exact(position, count)[:])
    position += count.to_uint64()
    remaining -= count.to_uint64()
  }
  crc.value()
}
