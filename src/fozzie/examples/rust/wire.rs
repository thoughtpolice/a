// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

fn nibble(byte: u8) -> Option<usize> {
    match byte {
        b'0'..=b'9' => Some(usize::from(byte - b'0')),
        b'a'..=b'f' => Some(usize::from(byte - b'a') + 10),
        b'A'..=b'F' => Some(usize::from(byte - b'A') + 10),
        _ => None,
    }
}

fn frame(input: &[u8]) -> Option<(u8, &[u8])> {
    let rest = input.strip_prefix(b"FZ")?;
    let (&kind, rest) = rest.split_first()?;
    let (&high, rest) = rest.split_first()?;
    let (&low, rest) = rest.split_first()?;
    let length = (nibble(high)? << 4) | nibble(low)?;
    if length > rest.len() {
        return None;
    }
    Some((kind, &rest[..length]))
}

fn record(payload: &[u8]) -> Option<(u8, usize, &[u8])> {
    let (&version, rest) = payload.split_first()?;
    if version != b'V' {
        return None;
    }
    let (&tag, rest) = rest.split_first()?;
    let (&offset, rest) = rest.split_first()?;
    let offset = nibble(offset)?;
    if tag == b'R' && offset >= rest.len() {
        return None;
    }
    Some((tag, offset, rest))
}

/// Decode a framed wire record and return its rolling checksum.
pub fn decode(input: &[u8]) -> Option<u64> {
    let (kind, payload) = frame(input)?;
    if kind != b'P' {
        return None;
    }
    let (tag, offset, data) = record(payload)?;
    let checksum = data
        .iter()
        .fold(0_u64, |state, byte| state.rotate_left(5) ^ u64::from(*byte));
    let probe = if tag == b'R' {
        u64::from(data[offset + 1])
    } else {
        0
    };
    Some(checksum ^ probe)
}
