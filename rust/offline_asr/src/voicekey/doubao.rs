use super::audio;
use super::pb::{self, PBuf};
use super::util::{data_file, join_sentences, now_ms};
use super::ws::{self, AbortOnDrop};
use super::{opus, Audio, Partial};
use anyhow::{anyhow, bail, Result};
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio_tungstenite::tungstenite::Message;

const WS_URL: &str = "wss://frontier-audio-ime-ws.doubao.com/ocean/api/v1/ws";
const OK: i64 = 20_000_000;
/// 官方客户端内置 ASR app key（1.4.6 IAsr.b()）；settings 下发的 app_key 已被部分设备拒绝（service discovery failure）
const APP_KEY: &str = "OrnqKvSSrs";
const FIRST: u64 = 1;
const MIDDLE: u64 = 3;
const LAST: u64 = 9;

/// 豆包输入法流式识别：asr.AsrRequest protobuf over WSS，Opus 20ms 帧
fn request(
    token: &str,
    method: &str,
    payload: &str,
    audio: &[u8],
    rid: &str,
    frame: u64,
) -> Message {
    let mut pb = PBuf::new();
    if !token.is_empty() {
        pb = pb.s(2, token);
    }
    pb = pb.s(3, "ASR").s(5, method);
    if !payload.is_empty() {
        pb = pb.s(6, payload);
    }
    if !audio.is_empty() {
        pb = pb.b(7, audio);
    }
    pb = pb.s(8, rid);
    if frame != 0 {
        pb = pb.v(9, frame);
    }
    Message::Binary(pb.0.into())
}

struct Response {
    event: String,
    status: i64,
    message: String,
    result: String,
}

impl Response {
    fn parse(data: &[u8]) -> Result<Self> {
        let f = pb::parse(data)?;
        Ok(Self {
            event: f.string(4).unwrap_or_default(),
            status: f.varint(5).unwrap_or(0) as i32 as i64,
            message: f.string(6).unwrap_or_default(),
            result: f.string(7).unwrap_or_default(),
        })
    }
    fn failed(&self) -> anyhow::Error {
        anyhow!("豆包 {} {}: {}", self.event, self.status, self.message)
    }
}

/// 上游按句定稿（index 递增，同一句可能再次定稿按 index 覆盖）；展示 = 已定稿句 + 当前句
#[derive(Default)]
struct Transcript {
    sentences: BTreeMap<i64, String>,
    current: String,
    next_index: i64,
}

impl Transcript {
    fn result(&self) -> String {
        let mut parts: Vec<String> = self.sentences.values().cloned().collect();
        if !self.current.is_empty() {
            parts.push(self.current.clone());
        }
        join_sentences(&parts)
    }

    fn update(&mut self, json: &str) -> Option<String> {
        let v: Value = serde_json::from_str(json).ok()?;
        let results = v.get("results")?.as_array()?;
        // 新后端：results[0] 为整段累计文本，其余为辅助候选（无 index）
        if !results.iter().any(|r| r.get("index").is_some()) {
            let text = results.first()?["text"]
                .as_str()
                .filter(|t| !t.is_empty())?;
            self.sentences.clear();
            self.current = text.to_string();
            return Some(self.current.clone());
        }
        for r in results {
            let Some(t) = r["text"].as_str().filter(|t| !t.is_empty()) else {
                continue;
            };
            let fin = r["extra"]["nonstream_result"].as_bool().unwrap_or(false)
                || (r["is_interim"].as_bool() == Some(false)
                    && r["is_vad_finished"].as_bool() == Some(true));
            if fin {
                let idx = r["index"].as_i64().unwrap_or(self.next_index);
                self.sentences.insert(idx, t.to_string());
                self.next_index = self.next_index.max(idx + 1);
                self.current.clear();
            } else {
                self.current = t.to_string();
            }
        }
        let mut parts: Vec<String> = self.sentences.values().cloned().collect();
        parts.push(self.current.clone());
        Some(join_sentences(&parts))
    }
}

pub async fn run(
    data_dir: PathBuf,
    mut audio: Audio,
    partial: Partial,
    ready: tokio::sync::oneshot::Sender<()>,
) -> Result<String> {
    // Keep one bounded-in-practice utterance so VoiceKey's rejected-device retry
    // can replay it once using a newly registered identity.
    let (ftx, frx) = tokio::sync::mpsc::unbounded_channel();
    let kept = Arc::new(Mutex::new(Vec::new()));
    let copy = kept.clone();
    let tee = tokio::spawn(async move {
        while let Some(frame) = audio.recv().await {
            copy.lock().unwrap().push(frame.clone());
            if ftx.send(frame).is_err() {
                break;
            }
        }
    });
    let partial: Arc<Partial> = Arc::new(partial);
    let mut readiness = Some(ready);
    let result = match session(frx, partial.clone(), &data_dir, &mut readiness).await {
        Err(Fail::Rejected(error)) => {
            DoubaoDevice::reset(&data_dir);
            let (retry_tx, retry_rx) = tokio::sync::mpsc::unbounded_channel();
            let frames = std::mem::take(&mut *kept.lock().unwrap());
            let replay = tokio::spawn(async move {
                for frame in frames {
                    if retry_tx.send(frame).is_err() {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            });
            let retry = session(retry_rx, partial, &data_dir, &mut readiness)
                .await
                .map_err(|retry_error| {
                    DoubaoDevice::reset(&data_dir);
                    anyhow!("{error}；换设备重试：{}", retry_error.into_inner())
                });
            let _ = replay.await;
            retry
        }
        result => result.map_err(Fail::into_inner),
    };
    tee.abort();
    let _ = tee.await;
    result
}

/// Rejected：服务端判会话失败且无任何结果，可换设备重试
enum Fail {
    Other(anyhow::Error),
    Rejected(anyhow::Error),
}
impl Fail {
    fn into_inner(self) -> anyhow::Error {
        match self {
            Fail::Other(e) | Fail::Rejected(e) => e,
        }
    }
}
impl<E: Into<anyhow::Error>> From<E> for Fail {
    fn from(e: E) -> Self {
        Fail::Other(e.into())
    }
}

async fn session(
    audio: Audio,
    partial: Arc<Partial>,
    data_dir: &Path,
    readiness: &mut Option<tokio::sync::oneshot::Sender<()>>,
) -> std::result::Result<String, Fail> {
    {
        let mut audio = audio::lead(audio);
        let device = DoubaoDevice::load(data_dir).await?;
        let rid = uuid::Uuid::new_v4().to_string();
        let url = format!("{WS_URL}?aid=401734&device_id={}", device.did);
        let ua = device.phone.ua();
        let ws = ws::connect(
            &url,
            &[
                ("User-Agent", &ua),
                ("proto-version", "v2"),
                ("x-custom-keepalive", "true"),
            ],
        )
        .await?;
        let (mut tx, mut rx) = ws.split();

        let session = json!({
            "audio_info": {"channel": 1, "format": "speech_opus", "sample_rate": 16000},
            "enable_punctuation": true,
            "enable_speech_rejection": true,
            "extra": {"app_name": "oime", "cell_compress_rate": 8, "did": device.did,
                      "enable_asr_threepass": false, "enable_asr_twopass": true, "input_mode": "stream"},
        })
        .to_string();
        let handshake = async {
            tx.send(request(APP_KEY, "StartTask", "", &[], &rid, 0))
                .await?;
            expect(&mut rx, "TaskStarted").await?;
            tx.send(request(APP_KEY, "StartSession", &session, &[], &rid, 0))
                .await?;
            expect(&mut rx, "SessionStarted").await
        };
        if let Err(e) = handshake.await {
            DoubaoDevice::reset(data_dir);
            return Err(e.into());
        }

        if let Some(ready) = readiness.take() {
            let _ = ready.send(());
        }

        let transcript = Arc::new(Mutex::new(Transcript::default()));
        let t = transcript.clone();
        let receiver = AbortOnDrop(tokio::spawn(async move {
            loop {
                // 静音期间上游不回包，超时只兜底；结束阶段由外层限时
                let r = Response::parse(&ws::recv(&mut rx, Duration::from_secs(600)).await?)?;
                if !r.result.is_empty() {
                    let text = t.lock().unwrap().update(&r.result);
                    if let Some(text) = text {
                        partial(&text);
                    }
                }
                if r.event.ends_with("Failed") {
                    return Err(r.failed());
                }
                if r.event == "SessionFinished" {
                    return Ok(());
                }
            }
        }));

        let mut enc = opus::Opus::new(opus::VOIP, 16000, 5)?;
        let ts0 = now_ms();
        let meta = |i: u64| format!(r#"{{"extra":{{}},"timestamp_ms":{}}}"#, ts0 + i * 20);
        let mut index = 0u64;
        while let Some(frame) = audio.recv().await {
            let pkt = enc.encode(&frame)?;
            let kind = if index == 0 { FIRST } else { MIDDLE };
            tx.send(request("", "TaskRequest", &meta(index), &pkt, &rid, kind))
                .await?;
            index += 1;
        }
        tx.send(request("", "TaskRequest", &meta(index), &[], &rid, LAST))
            .await?;
        tx.send(request(APP_KEY, "FinishSession", "", &[], &rid, 0))
            .await?;

        let limit = Duration::from_secs_f64(10.0 + index as f64 / 200.0);
        let mut receiver = receiver;
        let outcome = match tokio::time::timeout(limit, &mut receiver).await {
            Ok(r) => r.map_err(|e| anyhow!("{e}")).and_then(|r| r),
            Err(_) => Err(anyhow!("豆包定稿超时")),
        };
        let _ = tx.close().await;
        let text = transcript.lock().unwrap().result();
        match outcome {
            // 如设备被服务端拉黑后的 service discovery failure
            Err(e) if text.is_empty() && e.to_string().contains("Failed") => Err(Fail::Rejected(e)),
            Err(e) if text.is_empty() => Err(e.into()),
            _ => Ok(text),
        }
    }
}

async fn expect<S>(rx: &mut S, event: &str) -> Result<()>
where
    S: futures_util::Stream<Item = Result<Message, tokio_tungstenite::tungstenite::Error>> + Unpin,
{
    loop {
        let r = Response::parse(&ws::recv(rx, Duration::from_secs(10)).await?)?;
        if r.event.ends_with("Failed") || (r.event == event && r.status != OK) {
            return Err(r.failed());
        }
        if r.event == event {
            return Ok(());
        }
    }
}

/// 设备注册 + settings 拉取 asr app_key，本地缓存复用
#[derive(Serialize, Deserialize, Clone)]
struct DoubaoDevice {
    did: String,
    /// 注册时随机，随 did 固定；旧缓存缺省为原来的 Pixel 7 Pro
    #[serde(default)]
    phone: Phone,
}

const APP: &[(&str, &str)] = &[
    ("aid", "401734"),
    ("app_name", "oime"),
    ("channel", "official"),
    ("version_code", "100406010"),
    ("version_name", "1.4.6"),
    ("manifest_version_code", "100406010"),
    ("update_version_code", "100406010"),
    ("package", "com.bytedance.android.doubaoime"),
];
/// 真实机型：brand, model, Android 版本, API, build, resolution, dpi
const PHONES: &[[&str; 7]] = &[
    [
        "google",
        "Pixel 7 Pro",
        "16",
        "36",
        "BP2A.250605.031.A2",
        "1080*2340",
        "420",
    ],
    [
        "google",
        "Pixel 8",
        "15",
        "35",
        "AP4A.250205.002",
        "1080*2400",
        "420",
    ],
    [
        "google",
        "Pixel 9",
        "15",
        "35",
        "AP4A.250205.002",
        "1080*2424",
        "420",
    ],
    [
        "google",
        "Pixel 6",
        "14",
        "34",
        "AP2A.240805.005",
        "1080*2400",
        "420",
    ],
    [
        "samsung",
        "SM-S9210",
        "14",
        "34",
        "UP1A.231005.007",
        "1080*2340",
        "480",
    ],
    [
        "samsung",
        "SM-S9280",
        "14",
        "34",
        "UP1A.231005.007",
        "1080*2340",
        "450",
    ],
    [
        "samsung",
        "SM-S9180",
        "14",
        "34",
        "UP1A.231005.007",
        "1080*2316",
        "450",
    ],
    [
        "Xiaomi",
        "23127PN0CC",
        "14",
        "34",
        "UKQ1.230804.001",
        "1200*2670",
        "440",
    ],
    [
        "Xiaomi",
        "2211133C",
        "14",
        "34",
        "UKQ1.230804.001",
        "1080*2400",
        "440",
    ],
    [
        "Xiaomi",
        "24129PN74C",
        "15",
        "35",
        "AQ3A.240912.001",
        "1200*2670",
        "440",
    ],
    [
        "Redmi",
        "23090RA98C",
        "14",
        "34",
        "UKQ1.231003.002",
        "1220*2712",
        "440",
    ],
    [
        "Redmi",
        "23113RKC6C",
        "14",
        "34",
        "UKQ1.231003.002",
        "1440*3200",
        "560",
    ],
    [
        "vivo",
        "V2309A",
        "14",
        "34",
        "UP1A.231005.007",
        "1260*2800",
        "480",
    ],
    [
        "vivo",
        "V2324A",
        "14",
        "34",
        "UP1A.231005.007",
        "1260*2800",
        "480",
    ],
    [
        "OPPO",
        "PHZ110",
        "14",
        "34",
        "UKQ1.231108.001",
        "1264*2780",
        "480",
    ],
    [
        "OnePlus",
        "PJD110",
        "14",
        "34",
        "UKQ1.230924.001",
        "1440*3168",
        "560",
    ],
    [
        "OnePlus",
        "PJE110",
        "14",
        "34",
        "UKQ1.230924.001",
        "1264*2780",
        "480",
    ],
];

#[derive(Serialize, Deserialize, Clone)]
struct Phone {
    brand: String,
    model: String,
    os: String,
    api: String,
    build: String,
    resolution: String,
    dpi: String,
}

impl Default for Phone {
    fn default() -> Self {
        Self::from(&PHONES[0])
    }
}

impl Phone {
    fn from(p: &[&str; 7]) -> Self {
        let [brand, model, os, api, build, resolution, dpi] = p.map(String::from);
        Self {
            brand,
            model,
            os,
            api,
            build,
            resolution,
            dpi,
        }
    }

    fn random() -> Self {
        Self::from(&PHONES[rand::random::<usize>() % PHONES.len()])
    }

    fn ua(&self) -> String {
        format!(
            "com.bytedance.android.doubaoime/100406010 (Linux; U; Android {}; en_US; {}; Build/{}; Cronet/TTNetVersion:94cf429a 2025-11-17 QuicVersion:1f89f732 2025-05-08)",
            self.os, self.model, self.build
        )
    }

    fn params(&self) -> Vec<(&'static str, String)> {
        let mut v: Vec<(&str, String)> = APP.iter().map(|(k, v)| (*k, v.to_string())).collect();
        v.extend([
            ("device_platform", "android".into()),
            ("os", "android".into()),
            ("os_api", self.api.clone()),
            ("os_version", self.os.clone()),
            ("device_type", self.model.clone()),
            ("device_brand", self.brand.clone()),
            ("device_model", self.model.clone()),
            ("resolution", self.resolution.clone()),
            ("dpi", self.dpi.clone()),
            ("language", "zh".into()),
            ("timezone", "8".into()),
            ("access", "wifi".into()),
            ("rom", self.build.clone()),
            ("rom_version", self.build.clone()),
        ]);
        v
    }
}

impl DoubaoDevice {
    fn file(data_dir: &Path) -> PathBuf {
        data_file(data_dir, "doubao.json")
    }

    async fn load(data_dir: &Path) -> Result<Self> {
        if let Some(device) = std::fs::read(Self::file(data_dir))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        {
            return Ok(device);
        }
        let device = Self::register().await?;
        std::fs::create_dir_all(data_dir)?;
        let _ = std::fs::write(Self::file(data_dir), serde_json::to_vec(&device)?);
        Ok(device)
    }

    fn reset(data_dir: &Path) {
        let _ = std::fs::remove_file(Self::file(data_dir));
    }

    async fn post(
        url: &str,
        ua: &str,
        query: &[(&str, String)],
        body: Vec<u8>,
        ctype: &str,
    ) -> Result<Value> {
        let resp = reqwest::Client::new()
            .post(url)
            .query(query)
            .timeout(Duration::from_secs(10))
            .header("User-Agent", ua)
            .header("Content-Type", ctype)
            .body(body)
            .send()
            .await?;
        if resp.status() != 200 {
            bail!("豆包设备注册 HTTP 失败");
        }
        Ok(resp.json().await.unwrap_or(Value::Null))
    }

    async fn register() -> Result<Self> {
        let phone = Phone::random();
        let cdid = uuid::Uuid::new_v4().to_string();
        let now = now_ms().to_string();
        let mut q = phone.params();
        let mut header = serde_json::Map::new();
        for (k, v) in &q {
            header.insert(k.to_string(), json!(v));
        }
        let extra = json!({
            "device_id": 0, "install_id": 0, "cdid": cdid,
            "openudid": format!("{:016x}", rand::random::<u64>()),
            "clientudid": uuid::Uuid::new_v4().to_string(),
            "region": "CN", "tz_name": "Asia/Shanghai", "tz_offset": 28800,
            "sim_region": "cn", "carrier_region": "cn", "cpu_abi": "arm64-v8a", "build_serial": "unknown",
            "not_request_sender": 0, "sig_hash": "", "google_aid": "", "mc": "", "serial_number": "",
        });
        header.extend(extra.as_object().unwrap().clone());
        let body =
            json!({"magic_tag": "ss_app_log", "header": header, "_gen_time": now.parse::<u64>()?});

        q.extend([
            ("ssmix", "a".into()),
            ("_rticket", now.clone()),
            ("cdid", cdid.clone()),
            ("ac", "wifi".into()),
        ]);
        let reg = Self::post(
            "https://log-klink.zijieapi.com/service/2/device_register/",
            &phone.ua(),
            &q,
            serde_json::to_vec(&body)?,
            "application/json",
        )
        .await?;
        let did = reg["device_id_str"]
            .as_str()
            .map(String::from)
            .or_else(|| reg["device_id"].as_u64().map(|n| n.to_string()))
            .unwrap_or_default();
        if did.is_empty() || did == "0" {
            bail!("豆包设备注册被拒绝");
        }

        Ok(Self { did, phone })
    }
}

#[cfg(test)]
mod tests {
    use super::Transcript;

    #[test]
    fn result_keeps_unfinished_sentence() {
        let mut t = Transcript::default();
        let shown = t.update(
            r#"{"results":[
                {"text":"第一句","index":0,"is_interim":false,"is_vad_finished":true},
                {"text":"还没定稿","index":1,"is_interim":true}
            ]}"#,
        );
        assert_eq!(shown.as_deref(), Some("第一句还没定稿"));
        assert_eq!(t.result(), "第一句还没定稿");
    }

    #[test]
    fn new_result_shape_replaces_the_visible_transcript() {
        let mut t = Transcript::default();
        t.update(
            r#"{"results":[{"text":"旧句","index":0,"is_interim":false,"is_vad_finished":true}]}"#,
        );

        let shown = t.update(r#"{"results":[{"text":"床前明月光"}]}"#);

        assert_eq!(shown.as_deref(), Some("床前明月光"));
        assert_eq!(t.result(), "床前明月光");
    }
}
