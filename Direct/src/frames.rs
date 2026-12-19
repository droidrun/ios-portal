//! Turns the display stream's RTP packets into whole HEVC pictures.

use idevice::core_device::{HevcDepacketizer, RtpPacket, is_rtcp};

const NAL_TYPE_AUD: u8 = 35;

/// Collects RTP packets and hands out each picture, in Annex-B, once its last packet (the marker) is in.
#[derive(Default)]
pub struct Pictures {
    depacketizer: HevcDepacketizer,
}

impl Pictures {
    pub fn push(&mut self, datagram: &[u8]) -> Option<Vec<u8>> {
        if is_rtcp(datagram) {
            return None;
        }
        let packet = RtpPacket::parse(datagram)?;
        self.depacketizer.push(packet.sequence_number, packet.timestamp, packet.payload);
        if !packet.marker {
            return None;
        }
        let picture = without_access_unit_delimiters(&self.depacketizer.take_output());
        (!picture.is_empty()).then_some(picture)
    }
}

/// Drops access unit delimiters: the depacketizer writes one when the next picture starts, after we cut.
fn without_access_unit_delimiters(annexb: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(annexb.len());
    for nal in nal_units(annexb) {
        if nal.first().map(|b| (b >> 1) & 0x3f) != Some(NAL_TYPE_AUD) {
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(nal);
        }
    }
    out
}

/// The NAL units of an Annex-B stream written with 4-byte start codes.
fn nal_units(annexb: &[u8]) -> Vec<&[u8]> {
    let mut starts = Vec::new();
    let mut i = 0;
    while i + 4 <= annexb.len() {
        if annexb[i..i + 4] == [0, 0, 0, 1] {
            starts.push(i + 4);
            i += 4;
        } else {
            i += 1;
        }
    }
    starts
        .iter()
        .enumerate()
        .map(|(n, &s)| &annexb[s..starts.get(n + 1).map_or(annexb.len(), |&e| e - 4)])
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rtp(seq: u16, ts: u32, marker: bool, payload: &[u8]) -> Vec<u8> {
        let mut p = vec![0x80, if marker { 0x80 | 100 } else { 100 }];
        p.extend_from_slice(&seq.to_be_bytes());
        p.extend_from_slice(&ts.to_be_bytes());
        p.extend_from_slice(&0x1234_5678u32.to_be_bytes());
        p.extend_from_slice(payload);
        p
    }

    fn nal(kind: u8, body: &[u8]) -> Vec<u8> {
        let mut n = vec![kind << 1, 1];
        n.extend_from_slice(body);
        n
    }

    #[test]
    fn a_picture_comes_out_at_its_marker() {
        let mut p = Pictures::default();
        assert_eq!(p.push(&rtp(1, 10, false, &nal(1, &[1, 2]))), None);
        let picture = p.push(&rtp(2, 10, true, &nal(1, &[3]))).unwrap();
        assert_eq!(nal_units(&picture), vec![&nal(1, &[1, 2])[..], &nal(1, &[3])[..]]);
    }

    #[test]
    fn fragments_are_joined_and_delimiters_dropped() {
        let mut p = Pictures::default();
        p.push(&rtp(1, 10, true, &nal(1, &[9])));
        // FU: NAL header of type 49, FU header with start/end bits and the original type 1.
        let fu = |flags: u8, body: &[u8]| {
            let mut v = vec![49 << 1, 1, flags | 1];
            v.extend_from_slice(body);
            v
        };
        assert_eq!(p.push(&rtp(2, 20, false, &fu(0x80, &[1, 2]))), None);
        let picture = p.push(&rtp(3, 20, true, &fu(0x40, &[3]))).unwrap();
        assert_eq!(nal_units(&picture), vec![&nal(1, &[1, 2, 3])[..]]);
    }

    #[test]
    fn rtcp_and_junk_are_ignored() {
        let mut p = Pictures::default();
        assert_eq!(p.push(&[0x80, 200, 0, 1, 0, 0, 0, 0]), None);
        assert_eq!(p.push(&[1, 2, 3]), None);
    }
}
