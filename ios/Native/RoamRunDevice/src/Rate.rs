//! Encore: how much video the phone may send. Encore reads it on the phone itself, often behind another app where it gets little
//! time, and a reader that can't keep up shows the past. The offer idevice makes copies a Mac's, with room for 6 to 100 Mbit/s.

use std::io::{Read, Write};

/// Bits a second, unless ENCORE_RATE says otherwise (for measuring).
const LIMIT: u64 = 2_500_000;
const BLOB: &str = "avcMediaStreamNegotiatorMediaBlob";

pub(crate) fn limited(offer: Vec<u8>) -> Vec<u8> {
    let limit = std::env::var("ENCORE_RATE").ok().and_then(|v| v.parse().ok()).unwrap_or(LIMIT);
    lower(&offer, limit).unwrap_or(offer)
}

/// The same offer with every bandwidth in it at most `limit`; none where it isn't built as expected.
fn lower(offer: &[u8], limit: u64) -> Option<Vec<u8>> {
    let mut value: plist::Value = plist::from_bytes(offer).ok()?;
    let packed = value.as_dictionary()?.get(BLOB)?.as_data()?;
    let mut raw = Vec::new();
    flate2::read::ZlibDecoder::new(packed).read_to_end(&mut raw).ok()?;
    let mut zip = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    zip.write_all(&ladder(&raw, limit)?).ok()?;
    value.as_dictionary_mut()?.insert(BLOB.into(), plist::Value::Data(zip.finish().ok()?));
    let mut out = Vec::new();
    value.to_writer_binary(&mut out).ok()?;
    Some(out)
}

/// Field 9 holds the settings, each {1: which, 2: value, 3: for which network}. Which = 0 is a bandwidth.
fn ladder(raw: &[u8], limit: u64) -> Option<Vec<u8>> {
    let (mut at, mut out) = (0, Vec::with_capacity(raw.len()));
    while at < raw.len() {
        let from = at;
        let (tag, body) = field(raw, &mut at)?;
        if tag != (9 << 3 | 2) { out.extend_from_slice(&raw[from..at]); continue }
        let (mut i, mut parts) = (0, Vec::new());
        while i < body.len() {
            let tag = varint(body, &mut i)?;
            if tag & 7 != 0 { return None }
            parts.push((tag, varint(body, &mut i)?));
        }
        // Zero may be left out, as protobuf does.
        let bandwidth = parts.iter().all(|&(tag, v)| tag != 1 << 3 || v == 0);
        let mut inner = Vec::new();
        for (tag, value) in parts {
            put(&mut inner, tag);
            put(&mut inner, if bandwidth && tag == 2 << 3 { value.min(limit) } else { value });
        }
        put(&mut out, tag);
        put(&mut out, inner.len() as u64);
        out.extend_from_slice(&inner);
    }
    Some(out)
}

/// The next field's tag, and its bytes where it has a length.
fn field<'a>(raw: &'a [u8], at: &mut usize) -> Option<(u64, &'a [u8])> {
    let tag = varint(raw, at)?;
    let size = match tag & 7 {
        0 => { varint(raw, at)?; return Some((tag, &[])) }
        1 => 8,
        2 => varint(raw, at)? as usize,
        5 => 4,
        _ => return None,
    };
    let body = raw.get(*at..at.checked_add(size)?)?;
    *at += size;
    Some((tag, body))
}
fn varint(raw: &[u8], at: &mut usize) -> Option<u64> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let byte = *raw.get(*at)?;
        *at += 1;
        value |= u64::from(byte & 0x7f) << shift;
        if byte < 0x80 { return Some(value) }
    }
    None
}
fn put(out: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 { out.push(value as u8 | 0x80); value >>= 7 }
    out.push(value as u8);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_bandwidths_are_lowered() {
        let raw = idevice::core_device::display_stream::negotiation::build_screen_media_blob(77, 1 << 60);
        let settings = |raw: &[u8]| {
            let (mut at, mut out) = (0, Vec::new());
            while at < raw.len() {
                let (tag, body) = field(raw, &mut at).unwrap();
                if tag == 9 << 3 | 2 {
                    let (mut i, mut all) = (0, Vec::new());
                    while i < body.len() { let t = varint(body, &mut i).unwrap(); all.push((t >> 3, varint(body, &mut i).unwrap())) }
                    out.push(all);
                }
            }
            out
        };
        let (before, after) = (settings(&raw), settings(&ladder(&raw, 2_000_000).unwrap()));
        assert_eq!(before.len(), after.len());
        assert!(before.iter().flatten().any(|v| v.1 == 100_000_000) && !after.iter().flatten().any(|v| v.1 > 2_000_000));
        assert!(after.iter().flatten().any(|v| v.1 == 4100) && after.iter().flatten().any(|v| v.1 == 6500));
        assert_eq!(ladder(&raw, u64::MAX).unwrap(), raw);
    }

    #[test]
    fn something_else_is_left_alone() {
        assert_eq!(limited(vec![1, 2, 3]), [1, 2, 3]);
        assert!(ladder(&[0x4a, 9, 1], 5).is_none());
    }
}
