//! Online streaming backends ported from VoiceKey's Rust core.
//!
//! Upstream attribution and the Apache-2.0 license are recorded in
//! `third_party/voicekey/NOTICE.md`.

pub mod doubao;
pub mod wetype;

mod audio;
mod opus;
mod pb;
mod util;
mod ws;

pub(super) type Audio = tokio::sync::mpsc::UnboundedReceiver<Vec<i16>>;
pub(super) type Partial = Box<dyn Fn(&str) + Send + Sync>;
