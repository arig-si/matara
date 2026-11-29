use crate::domain::skill_archive::{self, Refusal};
use bytes::{Buf, Bytes};
use futures_util::{Stream, StreamExt};
use std::io::{self, Read};
use tokio::{sync::mpsc, task::JoinHandle};

const CHANNEL_CHUNKS: usize = 16;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Passed,
    Refused(Refusal),
}

pub struct ArchiveCheck {
    tx: Option<mpsc::Sender<Bytes>>,
    task: JoinHandle<Outcome>,
}

struct ChannelReader {
    rx: mpsc::Receiver<Bytes>,
    current: Bytes,
}

impl Read for ChannelReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        while self.current.is_empty() {
            match self.rx.blocking_recv() {
                Some(chunk) => self.current = chunk,
                None => return Ok(0),
            }
        }
        let n = buf.len().min(self.current.len());
        buf[..n].copy_from_slice(&self.current[..n]);
        self.current.advance(n);
        Ok(n)
    }
}

impl ArchiveCheck {
    pub fn start() -> ArchiveCheck {
        let (tx, rx) = mpsc::channel(CHANNEL_CHUNKS);
        let task = tokio::task::spawn_blocking(move || {
            let reader = ChannelReader {
                rx,
                current: Bytes::new(),
            };
            match skill_archive::inspect(reader) {
                Ok(_) => Outcome::Passed,
                Err(r) => Outcome::Refused(r),
            }
        });
        ArchiveCheck { tx: Some(tx), task }
    }

    pub fn tee<S>(&self, inner: S) -> impl Stream<Item = Result<Bytes, io::Error>> + Send + 'static
    where
        S: Stream<Item = Result<Bytes, io::Error>> + Send + Unpin + 'static,
    {
        let tx = self.tx.clone();
        futures_util::stream::unfold((inner, tx), |(mut inner, mut tx)| async move {
            match inner.next().await {
                Some(Ok(chunk)) => {
                    if let Some(t) = &tx
                        && t.send(chunk.clone()).await.is_err()
                    {
                        tx = None;
                    }
                    Some((Ok(chunk), (inner, tx)))
                }
                Some(Err(e)) => Some((Err(e), (inner, None))),
                None => None,
            }
        })
    }

    pub async fn finish(mut self) -> Outcome {
        self.tx = None;
        self.task.await.unwrap_or_else(|_| {
            Outcome::Refused(Refusal {
                code: crate::domain::error::FieldCode::InvalidFormat,
                detail: "the archive could not be read".to_owned(),
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::GzEncoder};
    use std::io::Write;

    fn tgz() -> Vec<u8> {
        let mut b = tar::Builder::new(GzEncoder::new(Vec::new(), Compression::default()));
        let mut h = tar::Header::new_gnu();
        h.set_size(8);
        h.set_mode(0o644);
        b.append_data(&mut h, "SKILL.md", &b"# Skill\n"[..])
            .unwrap();
        let mut gz = b.into_inner().unwrap();
        gz.flush().unwrap();
        gz.finish().unwrap()
    }

    async fn run(bytes: Vec<u8>, chunk: usize) -> (Vec<u8>, Outcome) {
        let check = ArchiveCheck::start();
        let chunks: Vec<Result<Bytes, io::Error>> = bytes
            .chunks(chunk)
            .map(|c| Ok(Bytes::copy_from_slice(c)))
            .collect();
        let mut out = Vec::new();
        let mut s = Box::pin(check.tee(futures_util::stream::iter(chunks)));
        while let Some(c) = s.next().await {
            out.extend_from_slice(&c.unwrap());
        }
        drop(s);
        (out, check.finish().await)
    }

    #[tokio::test]
    async fn passes_every_chunk_through_and_checks_the_archive() {
        let archive = tgz();
        let (out, outcome) = run(archive.clone(), 7).await;
        assert_eq!(out, archive);
        assert_eq!(outcome, Outcome::Passed);
    }

    #[tokio::test]
    async fn keeps_streaming_after_the_check_refuses() {
        let body: Vec<u8> = (0..200_000u32).map(|i| (i % 251) as u8).collect();
        let (out, outcome) = run(body.clone(), 1024).await;
        assert_eq!(out, body);
        assert!(matches!(outcome, Outcome::Refused(r) if r.detail.contains("not a valid tar.gz")));
    }
}
