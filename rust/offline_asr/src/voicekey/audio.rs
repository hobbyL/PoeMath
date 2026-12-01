use tokio::sync::mpsc;

use super::Audio;

pub const FRAME: usize = 320;
const LEAD: usize = 10;

pub struct Lead {
    rx: mpsc::Receiver<Vec<i16>>,
}

impl Lead {
    pub async fn recv(&mut self) -> Option<Vec<i16>> {
        self.rx.recv().await
    }
}

/// Match VoiceKey's 200ms VAD lead-in and real-time 20ms frame pacing.
pub fn lead(mut audio: Audio) -> Lead {
    let (tx, rx) = mpsc::channel(1);
    tokio::spawn(async move {
        let mut next = tokio::time::Instant::now();
        for _ in 0..LEAD {
            if !emit(&tx, vec![0; FRAME], &mut next).await {
                return;
            }
        }
        while let Some(frame) = audio.recv().await {
            if !emit(&tx, frame, &mut next).await {
                return;
            }
        }
    });
    Lead { rx }
}

async fn emit(
    tx: &mpsc::Sender<Vec<i16>>,
    frame: Vec<i16>,
    next: &mut tokio::time::Instant,
) -> bool {
    let now = tokio::time::Instant::now();
    if *next > now {
        tokio::time::sleep_until(*next).await;
    } else {
        *next = now;
    }
    if tx.send(frame).await.is_err() {
        return false;
    }
    *next += tokio::time::Duration::from_millis(20);
    true
}

#[cfg(test)]
mod tests {
    use super::{lead, FRAME};

    #[tokio::test]
    async fn lead_pads_silence_then_forwards_audio() {
        let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
        tx.send(vec![17; FRAME]).unwrap();
        drop(tx);
        let mut stream = lead(rx);
        let mut values = Vec::new();
        while let Some(frame) = stream.recv().await {
            values.push(frame[0]);
        }
        assert_eq!(values, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 17]);
    }
}
