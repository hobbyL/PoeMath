The FBank, quantized kernels, xnet parser, model loader and streaming decoder
under `rust/offline_asr/src/` are derived from `crates/wtlocal` in
J3n5en/voicekey at revision `9677c0d8f0a9ac9e4c9414470bdf0d3d50ffff08`
(v1.14.0, 2026-11-29). The online protocol modules under
`rust/offline_asr/src/voicekey/` are derived from `crates/core/src/doubao.rs`,
`wetype.rs`, `pb.rs`, `ws.rs`, `opus.rs` and the corresponding audio helpers in
the same VoiceKey v1.14.0 source snapshot. The upstream repository is licensed
under Apache-2.0; its license text is retained in this directory. Flutter/Rust
bridging, session lifecycle, app-private path handling and model installation
are PoeMath code.

The upstream README describes VoiceKey as intended “for learning and personal
use”. That statement is preserved here as an upstream notice; it does not
establish rights to Tencent's model package. The model is a separate Tencent
resource and is not included in this repository or application package. This
notice records provenance and is not a legal determination of permitted use.

VoiceKey's README also says the project is for learning and personal use, that
its analyzed vendor protocols may change or stop working, and that speech audio
is sent to the corresponding vendor. The ByteDance Doubao and Tencent WeChat
Input Method services and their protocols are not covered by VoiceKey's code
license.
