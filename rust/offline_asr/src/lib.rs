mod fbank;
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
mod kernels;
mod model;
mod online_asr;
mod pack;
mod stream;
mod xnet;

pub mod api;
pub mod voicekey;

pub use online_asr::OnlineAsrSession;

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

use anyhow::Result;

use crate::model::Model;
use crate::stream::Stream;

static MODEL_CACHE: OnceLock<Mutex<Option<(PathBuf, Arc<Model>)>>> = OnceLock::new();

fn load_model(path: &Path) -> Result<Arc<Model>> {
    let canonical = path.canonicalize()?;
    let cache = MODEL_CACHE.get_or_init(|| Mutex::new(None));
    let mut entry = cache.lock().unwrap_or_else(|poison| poison.into_inner());
    if let Some((cached_path, model)) = entry.as_ref() {
        if cached_path == &canonical {
            return Ok(Arc::clone(model));
        }
    }
    let model = Arc::new(Model::load(&canonical)?);
    *entry = Some((canonical, Arc::clone(&model)));
    Ok(model)
}

struct SessionState {
    stream: Option<Stream>,
    last_partial: String,
}

/// One isolated recognition session. The mutex serializes audio chunks that
/// arrive while FRB dispatches calls on its native worker pool.
pub struct AsrSession {
    state: Mutex<SessionState>,
}

impl AsrSession {
    fn new(model: Arc<Model>) -> Self {
        Self {
            state: Mutex::new(SessionState {
                stream: Some(Stream::new(model)),
                last_partial: String::new(),
            }),
        }
    }
}
