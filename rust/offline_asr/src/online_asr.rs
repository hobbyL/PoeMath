use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use tokio::sync::{mpsc, oneshot, watch, Mutex};
use tokio::task::{AbortHandle, JoinHandle};

use crate::voicekey::{self, Partial};

const FRAME_SAMPLES: usize = 320;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(45);
const FINAL_TIMEOUT: Duration = Duration::from_secs(30);

struct OnlineSessionState {
    audio: Option<mpsc::UnboundedSender<Vec<i16>>>,
    pending_samples: Vec<i16>,
    runner: Option<JoinHandle<Result<String, String>>>,
}

/// One VoiceKey-compatible online ASR session. Audio and text are temporary
/// session state; generated device identifiers are stored only in app support.
pub struct OnlineAsrSession {
    state: Mutex<OnlineSessionState>,
    latest_transcript: Arc<StdMutex<String>>,
    abort: AbortHandle,
    completed: watch::Receiver<bool>,
}

/// Constructed before spawning so even an unpolled, aborted task signals exit.
struct CompleteOnDrop(watch::Sender<bool>);

impl Drop for CompleteOnDrop {
    fn drop(&mut self) {
        self.0.send_replace(true);
    }
}

impl Drop for OnlineAsrSession {
    fn drop(&mut self) {
        self.abort.abort();
    }
}

pub async fn create_online_session(
    backend: String,
    app_support_dir: String,
) -> Result<OnlineAsrSession, String> {
    if backend != "doubao" && backend != "wetype" {
        return Err("不支持的在线识别模式".to_string());
    }
    let data_dir = PathBuf::from(app_support_dir);
    std::fs::create_dir_all(&data_dir).map_err(|_| "无法访问应用数据目录".to_string())?;

    let (audio_tx, audio_rx) = mpsc::unbounded_channel();
    let (ready_tx, ready_rx) = oneshot::channel();
    let latest_transcript = Arc::new(StdMutex::new(String::new()));
    let callback_transcript = Arc::clone(&latest_transcript);
    let runner_backend = backend.clone();
    let (completed_tx, completed) = watch::channel(false);
    let completion = CompleteOnDrop(completed_tx);
    let runner = tokio::spawn(async move {
        let _completion = completion;
        let partial: Partial = Box::new(move |text| {
            if let Ok(mut current) = callback_transcript.lock() {
                current.clear();
                current.push_str(text);
            }
        });
        let result = match runner_backend.as_str() {
            "doubao" => voicekey::doubao::run(data_dir, audio_rx, partial, ready_tx).await,
            "wetype" => voicekey::wetype::run(data_dir, audio_rx, partial, ready_tx).await,
            _ => unreachable!("validated backend"),
        };
        result.map_err(|_| "在线语音识别失败，请检查网络后重试".to_string())
    });

    match tokio::time::timeout(CONNECT_TIMEOUT, ready_rx).await {
        Ok(Ok(())) => Ok(OnlineAsrSession {
            abort: runner.abort_handle(),
            completed,
            state: Mutex::new(OnlineSessionState {
                audio: Some(audio_tx),
                pending_samples: Vec::new(),
                runner: Some(runner),
            }),
            latest_transcript,
        }),
        _ => {
            runner.abort();
            let _ = runner.await;
            Err(if backend == "doubao" {
                "豆包连接失败，请检查网络后重试".to_string()
            } else {
                "微信输入法连接失败，请检查网络后重试".to_string()
            })
        }
    }
}

pub async fn push_online_pcm(session: &OnlineAsrSession, samples: Vec<i16>) -> Result<(), String> {
    let mut state = session.state.lock().await;
    let audio = state
        .audio
        .as_ref()
        .cloned()
        .ok_or_else(|| "在线识别会话已结束".to_string())?;
    state.pending_samples.extend(samples);
    let complete_len = state.pending_samples.len() / FRAME_SAMPLES * FRAME_SAMPLES;
    if complete_len == 0 {
        return Ok(());
    }
    let complete: Vec<i16> = state.pending_samples.drain(..complete_len).collect();
    for frame in complete.chunks_exact(FRAME_SAMPLES) {
        audio
            .send(frame.to_vec())
            .map_err(|_| "在线识别连接已关闭".to_string())?;
    }
    Ok(())
}

pub fn latest_online_transcript(session: &OnlineAsrSession) -> String {
    session
        .latest_transcript
        .lock()
        .map(|text| text.clone())
        .unwrap_or_default()
}

pub async fn finish_online_session(session: &OnlineAsrSession) -> Result<String, String> {
    let mut state = session.state.lock().await;
    if let Some(audio) = state.audio.as_ref().cloned() {
        if !state.pending_samples.is_empty() {
            let mut final_frame = std::mem::take(&mut state.pending_samples);
            final_frame.resize(FRAME_SAMPLES, 0);
            let _ = audio.send(final_frame);
        }
    }
    state.audio.take();
    let mut runner = state
        .runner
        .take()
        .ok_or_else(|| "在线识别会话已结束".to_string())?;
    drop(state);
    match tokio::time::timeout(FINAL_TIMEOUT, &mut runner).await {
        Ok(Ok(result)) => result,
        Ok(Err(error)) if error.is_cancelled() => Err("在线识别已取消".to_string()),
        Ok(Err(_)) => Err("在线识别会话异常结束，请重试".to_string()),
        Err(_) => {
            runner.abort();
            let _ = runner.await;
            Err("等待在线识别定稿超时，请重试".to_string())
        }
    }
}

pub async fn cancel_online_session(session: &OnlineAsrSession) {
    let runner = {
        let mut state = session.state.lock().await;
        state.audio.take();
        state.pending_samples.clear();
        state.runner.take()
    };
    // finish may own the JoinHandle, but cancellation ownership stays here.
    session.abort.abort();
    if let Some(runner) = runner {
        let _ = runner.await;
    }
    let mut completed = session.completed.clone();
    let _ = completed.wait_for(|done| *done).await;
    if let Ok(mut text) = session.latest_transcript.lock() {
        text.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};

    struct RunningGuard(Arc<AtomicBool>);
    impl Drop for RunningGuard {
        fn drop(&mut self) {
            self.0.store(false, Ordering::SeqCst);
        }
    }

    fn test_session(
        wait_for_cancel: bool,
    ) -> (
        Arc<OnlineAsrSession>,
        oneshot::Receiver<Vec<Vec<i16>>>,
        Arc<AtomicBool>,
    ) {
        let (audio, mut incoming) = mpsc::unbounded_channel();
        let (closed_tx, closed_rx) = oneshot::channel();
        let (completed_tx, completed) = watch::channel(false);
        let completion = CompleteOnDrop(completed_tx);
        let running = Arc::new(AtomicBool::new(true));
        let guard = RunningGuard(Arc::clone(&running));
        let runner = tokio::spawn(async move {
            let _completion = completion;
            let _guard = guard;
            let mut frames = Vec::new();
            while let Some(frame) = incoming.recv().await {
                frames.push(frame);
            }
            let _ = closed_tx.send(frames);
            if wait_for_cancel {
                std::future::pending::<()>().await;
            }
            Ok("最终转写".to_string())
        });
        let session = Arc::new(OnlineAsrSession {
            abort: runner.abort_handle(),
            completed,
            state: Mutex::new(OnlineSessionState {
                audio: Some(audio),
                pending_samples: Vec::new(),
                runner: Some(runner),
            }),
            latest_transcript: Arc::new(StdMutex::new("临时文字".to_string())),
        });
        (session, closed_rx, running)
    }

    #[tokio::test]
    async fn cancel_during_finish_waits_for_background_task_to_exit() {
        let (session, input_closed, running) = test_session(true);
        let finishing_session = Arc::clone(&session);
        let finish = tokio::spawn(async move { finish_online_session(&finishing_session).await });
        tokio::time::timeout(Duration::from_secs(1), input_closed)
            .await
            .unwrap()
            .unwrap();
        assert!(session.state.lock().await.runner.is_none());
        tokio::time::timeout(Duration::from_secs(1), async {
            tokio::join!(
                cancel_online_session(&session),
                cancel_online_session(&session)
            );
        })
        .await
        .unwrap();
        assert!(!running.load(Ordering::SeqCst));
        assert_eq!(latest_online_transcript(&session), "");
        assert_eq!(finish.await.unwrap(), Err("在线识别已取消".to_string()));
        assert!(push_online_pcm(&session, vec![1, 2]).await.is_err());
    }

    #[tokio::test]
    async fn cancel_before_task_is_polled_still_completes() {
        let (session, _, running) = test_session(true);
        tokio::time::timeout(Duration::from_secs(1), cancel_online_session(&session))
            .await
            .unwrap();
        assert!(!running.load(Ordering::SeqCst));
        assert!(finish_online_session(&session).await.is_err());
    }

    #[tokio::test]
    async fn normal_finish_preserves_final_frame_and_result() {
        let (session, frames, running) = test_session(false);
        push_online_pcm(&session, vec![11; FRAME_SAMPLES + 1])
            .await
            .unwrap();
        assert_eq!(finish_online_session(&session).await.unwrap(), "最终转写");
        let frames = frames.await.unwrap();
        assert_eq!(frames.len(), 2);
        assert_eq!(frames[0], vec![11; FRAME_SAMPLES]);
        let mut final_frame = vec![0; FRAME_SAMPLES];
        final_frame[0] = 11;
        assert_eq!(frames[1], final_frame);
        assert!(!running.load(Ordering::SeqCst));
        cancel_online_session(&session).await;
        assert_eq!(latest_online_transcript(&session), "");
    }

    #[tokio::test]
    async fn dropping_session_aborts_owned_task() {
        let (session, _, running) = test_session(true);
        let mut completed = session.completed.clone();
        drop(session);
        tokio::time::timeout(Duration::from_secs(1), completed.wait_for(|done| *done))
            .await
            .unwrap()
            .unwrap();
        assert!(!running.load(Ordering::SeqCst));
    }
}
