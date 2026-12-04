use anyhow::{bail, Result};

/// Speech responses contain short transcripts/metadata, never model files.
pub const MAX_MESSAGE_BYTES: usize = 2 * 1024 * 1024;

pub fn uvarint(out: &mut Vec<u8>, mut n: u64) {
    while n >= 0x80 {
        out.push((n as u8 & 0x7f) | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
}

/// 极简 protobuf 编码
#[derive(Default)]
pub struct PBuf(pub Vec<u8>);

impl PBuf {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn v(mut self, field: u64, value: u64) -> Self {
        uvarint(&mut self.0, field << 3);
        uvarint(&mut self.0, value);
        self
    }
    pub fn b(mut self, field: u64, value: &[u8]) -> Self {
        uvarint(&mut self.0, field << 3 | 2);
        uvarint(&mut self.0, value.len() as u64);
        self.0.extend_from_slice(value);
        self
    }
    pub fn s(self, field: u64, value: &str) -> Self {
        self.b(field, value.as_bytes())
    }
    pub fn m(self, field: u64, sub: PBuf) -> Self {
        self.b(field, &sub.0)
    }
    /// 子消息 {1: k, 2: v}
    pub fn kv(self, field: u64, k: &str, v: &str) -> Self {
        self.m(field, PBuf::new().s(1, k).s(2, v))
    }
}

pub enum Val {
    Varint(u64),
    Bytes(Vec<u8>),
    Fixed,
}

pub struct Fields(pub Vec<(u64, Val)>);

pub fn read_varint(buf: &[u8], i: &mut usize) -> Result<u64> {
    let (mut v, mut shift) = (0u64, 0u32);
    loop {
        if *i >= buf.len() || shift >= 64 {
            bail!("protobuf varint 截断");
        }
        let b = buf[*i];
        *i += 1;
        if shift == 63 && b > 1 {
            bail!("protobuf varint 超出 u64 范围");
        }
        v |= ((b & 0x7f) as u64) << shift;
        if b < 0x80 {
            return Ok(v);
        }
        shift += 7;
    }
}

pub fn parse(buf: &[u8]) -> Result<Fields> {
    if buf.len() > MAX_MESSAGE_BYTES {
        bail!("protobuf 消息过大");
    }
    let mut out = Vec::new();
    let mut i = 0;
    while i < buf.len() {
        let tag = read_varint(buf, &mut i)?;
        let field = tag >> 3;
        match tag & 7 {
            0 => out.push((field, Val::Varint(read_varint(buf, &mut i)?))),
            1 | 5 => {
                let n = if tag & 7 == 1 { 8 } else { 4 };
                if n > buf.len() - i {
                    bail!("protobuf 字段截断");
                }
                i += n;
                out.push((field, Val::Fixed));
            }
            2 => {
                let n = usize::try_from(read_varint(buf, &mut i)?)?;
                if n > buf.len() - i {
                    bail!("protobuf 字段截断");
                }
                out.push((field, Val::Bytes(buf[i..i + n].to_vec())));
                i += n;
            }
            _ => bail!("不支持的 protobuf wire type"),
        }
    }
    Ok(Fields(out))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_overflowing_and_truncated_lengths() {
        let mut overflow = vec![0x0a];
        uvarint(&mut overflow, u64::MAX);
        assert!(parse(&overflow).is_err());
        assert!(parse(&[0x0a, 4, 1]).is_err());
        assert!(parse(&[0x09, 1]).is_err());
        assert!(parse(&[0x0d, 1]).is_err());
        let mut invalid_varint = vec![0xff; 9];
        invalid_varint.push(2);
        assert!(read_varint(&invalid_varint, &mut 0).is_err());
        assert!(parse(&vec![0; MAX_MESSAGE_BYTES + 1]).is_err());
    }

    #[test]
    fn valid_extreme_varints_and_nested_messages_round_trip() {
        for value in [0, 127, 128, u32::MAX as u64, u64::MAX] {
            let mut bytes = Vec::new();
            uvarint(&mut bytes, value);
            let mut offset = 0;
            assert_eq!(read_varint(&bytes, &mut offset).unwrap(), value);
            assert_eq!(offset, bytes.len());
        }
        let data = PBuf::new()
            .v(1, u64::MAX)
            .m(2, PBuf::new().s(3, "正常转写"))
            .0;
        let fields = parse(&data).unwrap();
        assert_eq!(fields.varint(1), Some(u64::MAX));
        assert_eq!(
            parse(fields.bytes(2).unwrap())
                .unwrap()
                .string(3)
                .as_deref(),
            Some("正常转写")
        );
    }
}

impl Fields {
    pub fn bytes(&self, f: u64) -> Option<&[u8]> {
        self.0.iter().find_map(|(k, v)| match v {
            Val::Bytes(b) if *k == f => Some(b.as_slice()),
            _ => None,
        })
    }
    pub fn varint(&self, f: u64) -> Option<u64> {
        self.0.iter().find_map(|(k, v)| match v {
            Val::Varint(n) if *k == f => Some(*n),
            _ => None,
        })
    }
    pub fn string(&self, f: u64) -> Option<String> {
        self.bytes(f)
            .map(|b| String::from_utf8_lossy(b).into_owned())
    }
}
