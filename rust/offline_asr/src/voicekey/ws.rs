use super::pb::MAX_MESSAGE_BYTES;
use anyhow::{anyhow, bail, Result};
use futures_util::{Stream, StreamExt};
use std::time::Duration;
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use tokio_tungstenite::tungstenite::{client::IntoClientRequest, http::HeaderValue, Message};
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

pub type Ws = WebSocketStream<MaybeTlsStream<TcpStream>>;

pub async fn connect(url: &str, headers: &[(&str, &str)]) -> Result<Ws> {
    let mut req = url.into_client_request()?;
    for (k, v) in headers {
        req.headers_mut().insert(
            tokio_tungstenite::tungstenite::http::HeaderName::from_bytes(k.as_bytes())?,
            HeaderValue::from_str(v)?,
        );
    }
    let config = WebSocketConfig {
        max_message_size: Some(MAX_MESSAGE_BYTES),
        max_frame_size: Some(MAX_MESSAGE_BYTES),
        ..WebSocketConfig::default()
    };
    let fut = tokio_tungstenite::connect_async_with_config(req, Some(config), false);
    let (ws, _) = tokio::time::timeout(Duration::from_secs(10), fut)
        .await
        .map_err(|_| anyhow!("连接服务器超时"))?
        .map_err(|e| anyhow!("连接服务器失败：{e}"))?;
    Ok(ws)
}

/// 收下一条数据帧（跳过 ping/pong），超时或关闭报错
pub async fn recv<S, E>(s: &mut S, timeout: Duration) -> Result<Vec<u8>>
where
    S: Stream<Item = Result<Message, E>> + Unpin,
    E: std::fmt::Display,
{
    recv_opt(s, timeout)
        .await?
        .ok_or_else(|| anyhow!("服务器响应超时"))
}

/// 与 [recv] 相同，超时返回 `None`。
pub async fn recv_opt<S, E>(s: &mut S, timeout: Duration) -> Result<Option<Vec<u8>>>
where
    S: Stream<Item = Result<Message, E>> + Unpin,
    E: std::fmt::Display,
{
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        let Ok(msg) = tokio::time::timeout_at(deadline, s.next()).await else {
            return Ok(None);
        };
        if let Some(data) = data(msg)? {
            return Ok(Some(data));
        }
    }
}

/// 数据帧取负载，控制帧返回 None，断开/关闭报错
pub fn data<E: std::fmt::Display>(msg: Option<Result<Message, E>>) -> Result<Option<Vec<u8>>> {
    match msg {
        None => bail!("连接已断开"),
        Some(Err(e)) => bail!("连接异常：{e}"),
        Some(Ok(Message::Binary(b))) => {
            if b.len() > MAX_MESSAGE_BYTES {
                bail!("服务器响应过大");
            }
            Ok(Some(b))
        }
        Some(Ok(Message::Text(t))) => {
            if t.len() > MAX_MESSAGE_BYTES {
                bail!("服务器响应过大");
            }
            Ok(Some(t.into_bytes()))
        }
        Some(Ok(Message::Close(_))) => bail!("服务器关闭了连接"),
        Some(Ok(_)) => Ok(None),
    }
}

/// JoinHandle 被丢弃时终止任务，保证外层 future 取消时不遗留后台任务
pub struct AbortOnDrop<T>(pub tokio::task::JoinHandle<T>);

impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

impl<T> std::future::Future for AbortOnDrop<T> {
    type Output = Result<T, tokio::task::JoinError>;
    fn poll(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Self::Output> {
        std::pin::Pin::new(&mut self.0).poll(cx)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn oversized_messages_fail_before_copying_and_control_frames_still_work() {
        assert!(data::<String>(Some(Ok(Message::Binary(vec![0; MAX_MESSAGE_BYTES + 1])))).is_err());
        assert!(
            data::<String>(Some(Ok(Message::Text("a".repeat(MAX_MESSAGE_BYTES + 1))))).is_err()
        );
        assert_eq!(
            data::<String>(Some(Ok(Message::Binary(vec![1, 2, 3])))).unwrap(),
            Some(vec![1, 2, 3])
        );
        assert_eq!(
            data::<String>(Some(Ok(Message::Ping(vec![])))).unwrap(),
            None
        );
    }
}
