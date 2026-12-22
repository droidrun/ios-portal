//! Sends files to the phone's cryptex service one step at a time.
//!
//! Each file goes on a stream of its own, begun with a short message the service answers. The library sends the
//! file without waiting for that answer. A small one can then be over before the service gets to it, which loses
//! it: the service goes on waiting for the file, and the load hangs. The relay here holds a file back until its
//! answer is in.

use idevice::{IdeviceError, ReadWrite, provider::RsdProvider, tcp::handle::AdapterHandle};
use std::io;
use std::time::Duration;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt, DuplexStream};
use tokio::sync::watch;
use tokio::time::timeout;

/// What opens an HTTP/2 connection, before the first frame.
const PREFACE_LEN: usize = 24;
const HEADER_LEN: usize = 9;
const DATA: u8 = 0;
/// Messages go on streams 1 and 3, files on the ones after.
const LAST_MESSAGE_STREAM: u32 = 3;
/// The phone answers within a few milliseconds.
const ANSWER_TIMEOUT: Duration = Duration::from_secs(10);
const BUFFER: usize = 1 << 20;

/// Connects like the tunnel it wraps, through the relay.
#[derive(Debug)]
pub struct OneByOne<'a>(pub &'a mut AdapterHandle);

impl RsdProvider for OneByOne<'_> {
    async fn connect_to_service_port(&mut self, port: u16) -> Result<Box<dyn ReadWrite>, IdeviceError> {
        let phone = self.0.connect_to_service_port(port).await?;
        let (library, ours) = tokio::io::duplex(BUFFER);
        tokio::spawn(relay(ours, phone));
        Ok(Box::new(library))
    }
}

/// Passes frames both ways until either side closes, which closes the other.
async fn relay(library: DuplexStream, phone: impl ReadWrite) {
    let (mut from_library, mut to_library) = tokio::io::split(library);
    let (mut from_phone, mut to_phone) = tokio::io::split(phone);
    let (answered, mut answers) = watch::channel(LAST_MESSAGE_STREAM);
    let up = async {
        let mut preface = [0; PREFACE_LEN];
        from_library.read_exact(&mut preface).await?;
        to_phone.write_all(&preface).await?;
        let mut begun = LAST_MESSAGE_STREAM;
        loop {
            let frame = Frame::read(&mut from_library).await?;
            to_phone.write_all(&frame.0).await?;
            to_phone.flush().await?;
            if frame.is_data() && frame.stream() > begun {
                begun = frame.stream();
                if !matches!(timeout(ANSWER_TIMEOUT, answers.wait_for(|s| *s >= begun)).await, Ok(Ok(_))) {
                    return Err::<(), _>(io::ErrorKind::TimedOut.into());
                }
            }
        }
    };
    let down = async {
        loop {
            let frame = Frame::read(&mut from_phone).await?;
            to_library.write_all(&frame.0).await?;
            if frame.is_data() && frame.stream() > LAST_MESSAGE_STREAM {
                answered.send_replace(frame.stream());
            }
        }
    };
    let _: io::Result<()> = tokio::select! { r = up => r, r = down => r };
}

/// An HTTP/2 frame, header included.
struct Frame(Vec<u8>);

impl Frame {
    async fn read(from: &mut (impl AsyncRead + Unpin)) -> io::Result<Self> {
        let mut bytes = vec![0; HEADER_LEN];
        from.read_exact(&mut bytes).await?;
        let len = u32::from_be_bytes([0, bytes[0], bytes[1], bytes[2]]) as usize;
        bytes.resize(HEADER_LEN + len, 0);
        from.read_exact(&mut bytes[HEADER_LEN..]).await?;
        Ok(Self(bytes))
    }

    fn is_data(&self) -> bool {
        self.0[3] == DATA
    }

    fn stream(&self) -> u32 {
        u32::from_be_bytes([self.0[5], self.0[6], self.0[7], self.0[8]]) & 0x7fff_ffff
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HEADERS: u8 = 1;

    fn frame(kind: u8, stream: u32, body: &[u8]) -> Vec<u8> {
        let mut f = (body.len() as u32).to_be_bytes()[1..].to_vec();
        f.extend([kind, 0]);
        f.extend(stream.to_be_bytes());
        f.extend(body);
        f
    }

    async fn next(from: &mut DuplexStream) -> Option<(u32, Vec<u8>)> {
        let f = timeout(Duration::from_millis(100), Frame::read(from)).await.ok()?.ok()?;
        Some((f.stream(), f.0[HEADER_LEN..].to_vec()))
    }

    async fn start() -> (DuplexStream, DuplexStream) {
        let (mut library, ours) = tokio::io::duplex(BUFFER);
        let (theirs, mut phone) = tokio::io::duplex(BUFFER);
        tokio::spawn(relay(ours, theirs));
        library.write_all(&[9; PREFACE_LEN]).await.unwrap();
        let mut preface = [0; PREFACE_LEN];
        phone.read_exact(&mut preface).await.unwrap();
        assert_eq!(preface, [9; PREFACE_LEN]);
        (library, phone)
    }

    #[tokio::test]
    async fn a_file_waits_for_the_answer_to_its_first_message() {
        let (mut library, mut phone) = start().await;
        for stream in [5, 7] {
            for (kind, body) in [(HEADERS, ""), (DATA, "begin"), (DATA, "file"), (DATA, "")] {
                library.write_all(&frame(kind, stream, body.as_bytes())).await.unwrap();
            }
        }
        for stream in [5, 7] {
            assert_eq!(next(&mut phone).await, Some((stream, vec![])));
            assert_eq!(next(&mut phone).await, Some((stream, b"begin".to_vec())));
            assert_eq!(next(&mut phone).await, None);
            phone.write_all(&frame(DATA, stream, b"answer")).await.unwrap();
            assert_eq!(next(&mut phone).await, Some((stream, b"file".to_vec())));
            assert_eq!(next(&mut phone).await, Some((stream, vec![])));
            assert_eq!(next(&mut library).await, Some((stream, b"answer".to_vec())));
        }
    }

    #[tokio::test]
    async fn messages_pass_at_once_and_a_close_reaches_the_other_side() {
        let (mut library, mut phone) = start().await;
        for body in [b"one", b"two"] {
            library.write_all(&frame(DATA, 1, body)).await.unwrap();
        }
        assert_eq!(next(&mut phone).await, Some((1, b"one".to_vec())));
        assert_eq!(next(&mut phone).await, Some((1, b"two".to_vec())));
        phone.write_all(&frame(DATA, 3, b"reply")).await.unwrap();
        drop(phone);
        assert_eq!(next(&mut library).await, Some((3, b"reply".to_vec())));
        assert_eq!(library.read(&mut [0; 1]).await.unwrap(), 0);
    }
}
