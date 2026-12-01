use std::fs;
use std::path::Path;
use std::sync::Arc;

use crate::{load_model, online_asr, pack, AsrSession, OnlineAsrSession};

const PARTIAL_EVERY_FRAMES: usize = 30;

pub fn model_ready(model_dir: String) -> bool {
    let path = Path::new(&model_dir);
    let ready = path.is_dir()
        && path.join("dict.decoder.utf8.txt").is_file()
        && fs::read_dir(path)
            .ok()
            .into_iter()
            .flatten()
            .filter_map(Result::ok)
            .any(|entry| entry.path().extension().is_some_and(|ext| ext == "xnet"));

    if !ready {
        let cache = crate::MODEL_CACHE.get_or_init(|| std::sync::Mutex::new(None));
        let mut entry = cache.lock().unwrap_or_else(|poison| poison.into_inner());
        if entry
            .as_ref()
            .is_some_and(|(cached_path, _)| cached_path.as_path() == path)
        {
            // Drop the manager's strong model reference after the files have
            // been removed. Active sessions keep their own Arc until released.
            *entry = None;
        }
    }

    ready
}

pub fn install_model(archive_path: String, target_dir: String) -> Result<(), String> {
    pack::unpack(Path::new(&archive_path), Path::new(&target_dir))
        .map_err(|error| format!("模型安装失败：{error:#}"))
}

pub fn validate_model(model_dir: String) -> Result<(), String> {
    load_model(Path::new(&model_dir))
        .map(|_| ())
        .map_err(|error| format!("模型加载失败：{error:#}"))
}

pub fn create_session(model_dir: String) -> Result<AsrSession, String> {
    let model =
        load_model(Path::new(&model_dir)).map_err(|error| format!("离线模型不可用：{error:#}"))?;
    Ok(AsrSession::new(Arc::clone(&model)))
}

pub fn push_pcm(session: &AsrSession, samples: Vec<i16>) -> Result<Option<String>, String> {
    if samples.is_empty() {
        return Ok(None);
    }
    let mut state = session
        .state
        .lock()
        .map_err(|_| "离线识别会话不可用".to_string())?;
    let partial = {
        let stream = state
            .stream
            .as_mut()
            .ok_or_else(|| "离线识别会话已结束".to_string())?;
        stream.push(&samples);
        if stream.fresh() < PARTIAL_EVERY_FRAMES {
            return Ok(None);
        }
        stream.partial()
    };
    if partial.is_empty() || partial == state.last_partial {
        return Ok(None);
    }
    state.last_partial.clone_from(&partial);
    Ok(Some(partial))
}

pub fn finish_session(session: &AsrSession) -> Result<String, String> {
    let mut state = session
        .state
        .lock()
        .map_err(|_| "离线识别会话不可用".to_string())?;
    let stream = state
        .stream
        .take()
        .ok_or_else(|| "离线识别会话已结束".to_string())?;
    Ok(stream.finish())
}

pub fn cancel_session(session: &AsrSession) {
    if let Ok(mut state) = session.state.lock() {
        state.stream = None;
        state.last_partial.clear();
    }
}

pub async fn create_online_session(
    backend: String,
    app_support_dir: String,
) -> Result<OnlineAsrSession, String> {
    online_asr::create_online_session(backend, app_support_dir).await
}

pub async fn push_online_pcm(session: &OnlineAsrSession, samples: Vec<i16>) -> Result<(), String> {
    online_asr::push_online_pcm(session, samples).await
}

pub fn latest_online_transcript(session: &OnlineAsrSession) -> String {
    online_asr::latest_online_transcript(session)
}

pub async fn finish_online_session(session: &OnlineAsrSession) -> Result<String, String> {
    online_asr::finish_online_session(session).await
}

pub async fn cancel_online_session(session: &OnlineAsrSession) {
    online_asr::cancel_online_session(session).await;
}
