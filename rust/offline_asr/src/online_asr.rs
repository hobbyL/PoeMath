use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use tokio::sync::{mpsc, oneshot, Mutex};
use tokio::task::JoinHandle;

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
    let runner = tokio::spawn(async move {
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
    if let Some(runner) = runner {
        runner.abort();
        let _ = runner.await;
    }
    if let Ok(mut text) = session.latest_transcript.lock() {
        text.clear();
    }
}
