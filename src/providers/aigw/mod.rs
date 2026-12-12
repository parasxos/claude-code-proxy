//! CERN AI Gateway (aigw.cern.ch), a LiteLLM deployment that accepts the
//! Anthropic Messages API. Requests pass through unchanged apart from the
//! model id and a per-model output cap, reusing the OpenCode HTTP client and
//! Messages passthrough.

use std::sync::Arc;

use async_trait::async_trait;
use axum::{
    Json,
    body::Body,
    http::StatusCode,
    response::{IntoResponse, Response},
};

use crate::anthropic::{
    error::json_error,
    schema::{CountTokensResponse, MessagesRequest},
};
use crate::provider::{
    CliHandlers, Generation, GenerationBody, Provider, ProviderError, ProviderErrorKind,
    RequestContext,
};
use crate::providers::kimi::count_tokens;
use crate::providers::opencode::client::{OpenCodeClient, OpenCodeError};
use crate::providers::opencode::messages;
use crate::providers::opencode::model::EndpointKind;

pub const DEFAULT_BASE_URL: &str = "https://aigw.cern.ch/v1";
pub const MODEL_PREFIX: &str = "aigw/";

/// Chat models on the public gateway list, with their maximum output tokens
/// (ml.docs.cern.ch/aigw/models). Embedding, speech and decision models are
/// left out because Claude Code cannot use them.
pub const MODELS: &[(&str, u32)] = &[
    ("glm-5.3-flash-int4", 131_072),
    ("qwen3.8-flash-next-int4", 65_536),
    ("qwen3.8-27b-fp16", 32_768),
    ("gemma-4-12b-it-qat-w4a16-ct", 32_768),
    ("gpt-oss-20b", 8_192),
    ("hf-qwen3-32b-awq", 4_096),
];

/// Output cap for models added through `CCP_AIGW_MODELS`.
const EXTRA_MODEL_MAX_OUTPUT: u32 = 8_192;

pub fn base_url() -> String {
    std::env::var("CCP_AIGW_BASE_URL")
        .ok()
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| DEFAULT_BASE_URL.to_string())
}

pub fn api_key() -> Option<String> {
    ["CCP_AIGW_API_KEY", "AIGW_KEY"]
        .iter()
        .find_map(|name| std::env::var(name).ok().filter(|value| !value.is_empty()))
}

/// The CERN SOCKS tunnel (`ssh -D 8080` to lxplus), used off-site.
pub const DEFAULT_SOCKS: &str = "127.0.0.1:8080";

/// How requests reach the gateway, from `CCP_AIGW_PROXY`:
/// unset means the SOCKS tunnel on 127.0.0.1:8080 whenever it is listening and
/// a direct connection otherwise; `direct` never uses a proxy; any other value
/// is a proxy URL used for every request (e.g. `socks5h://127.0.0.1:1080`).
pub fn proxy() -> anyhow::Result<Option<reqwest::Proxy>> {
    let setting = std::env::var("CCP_AIGW_PROXY").unwrap_or_default();
    match setting.trim() {
        "" => {
            let addr: std::net::SocketAddr = DEFAULT_SOCKS.parse()?;
            let url: reqwest::Url = format!("socks5h://{DEFAULT_SOCKS}").parse()?;
            Ok(Some(reqwest::Proxy::custom(move |_| {
                tunnel_listening(&addr).then(|| url.clone())
            })))
        }
        "direct" | "none" => Ok(None),
        url => Ok(Some(reqwest::Proxy::all(url)?)),
    }
}

/// A local port either accepts or refuses at once, so this check is cheap.
fn tunnel_listening(addr: &std::net::SocketAddr) -> bool {
    std::net::TcpStream::connect_timeout(addr, std::time::Duration::from_millis(200)).is_ok()
}

/// The current route, named in errors when the gateway cannot be reached.
pub fn route_description() -> String {
    match std::env::var("CCP_AIGW_PROXY").unwrap_or_default().trim() {
        "" => {
            let up = DEFAULT_SOCKS
                .parse()
                .map(|addr| tunnel_listening(&addr))
                .unwrap_or(false);
            format!(
                "auto: SOCKS tunnel {DEFAULT_SOCKS} when listening (now {}), else direct",
                if up { "up" } else { "down" }
            )
        }
        "direct" | "none" => "direct".to_string(),
        url => format!("proxy {url}"),
    }
}

fn extra_models() -> Vec<String> {
    std::env::var("CCP_AIGW_MODELS")
        .unwrap_or_default()
        .split(',')
        .map(str::trim)
        .filter(|id| !id.is_empty() && !MODELS.iter().any(|(known, _)| known == id))
        .map(str::to_string)
        .collect()
}

/// Bare and `aigw/`-prefixed ids, so either form routes here.
pub fn advertised_models() -> Vec<String> {
    let mut ids: Vec<String> = MODELS.iter().map(|(id, _)| (*id).to_string()).collect();
    ids.extend(extra_models());
    let prefixed: Vec<String> = ids.iter().map(|id| format!("{MODEL_PREFIX}{id}")).collect();
    ids.extend(prefixed);
    ids
}

/// Upstream model id and output cap for a requested model.
pub fn resolve(requested: &str) -> Option<(String, u32)> {
    let id = requested.strip_prefix(MODEL_PREFIX).unwrap_or(requested);
    if let Some((known, cap)) = MODELS.iter().find(|(known, _)| *known == id) {
        return Some(((*known).to_string(), *cap));
    }
    extra_models()
        .into_iter()
        .find(|extra| extra == id)
        .map(|extra| (extra, EXTRA_MODEL_MAX_OUTPUT))
}

fn prepare(body: &MessagesRequest, model: &str, cap: u32) -> serde_json::Result<serde_json::Value> {
    let mut value = messages::prepare_request(body, model)?;
    let requested = value["max_tokens"].as_u64().unwrap_or(u64::from(cap));
    value["max_tokens"] = serde_json::json!(requested.min(u64::from(cap)));
    Ok(value)
}

enum ClientState {
    Ready(Arc<OpenCodeClient>),
    Invalid(String),
}

pub struct AigwProvider {
    client: ClientState,
}

impl Default for AigwProvider {
    fn default() -> Self {
        Self::new()
    }
}

impl AigwProvider {
    pub fn new() -> Self {
        let client = proxy()
            .and_then(|proxy| OpenCodeClient::with_proxy(base_url(), api_key(), proxy))
            .map(|client| ClientState::Ready(Arc::new(client)))
            .unwrap_or_else(|error| ClientState::Invalid(error.to_string()));
        Self { client }
    }

    fn client(&self) -> Result<Arc<OpenCodeClient>, ProviderError> {
        match &self.client {
            ClientState::Ready(client) => Ok(client.clone()),
            ClientState::Invalid(error) => Err(ProviderError::new(
                StatusCode::INTERNAL_SERVER_ERROR,
                ProviderErrorKind::Api,
                format!("Invalid CERN AI Gateway configuration: {error}"),
            )),
        }
    }

    fn resolve_for(&self, body: &MessagesRequest) -> Result<(String, u32), ProviderError> {
        let requested = body.model.as_deref().unwrap_or_default();
        resolve(requested).ok_or_else(|| {
            ProviderError::new(
                StatusCode::BAD_REQUEST,
                ProviderErrorKind::InvalidRequest,
                format!("Unsupported CERN AI Gateway model: {requested}"),
            )
        })
    }

    fn check_key() -> Result<(), ProviderError> {
        if api_key().is_some() {
            return Ok(());
        }
        Err(ProviderError::new(
            StatusCode::UNAUTHORIZED,
            ProviderErrorKind::Authentication,
            "CERN AI Gateway API key is not configured; set CCP_AIGW_API_KEY or AIGW_KEY",
        ))
    }

    async fn buffered(
        &self,
        body: MessagesRequest,
        ctx: RequestContext,
    ) -> Result<Response, ProviderError> {
        Self::check_key()?;
        let (model, cap) = self.resolve_for(&body)?;
        let client = self.client()?;
        if let Some(monitor) = ctx.monitor.as_ref() {
            monitor.model_resolved(&ctx.req_id, &model);
            monitor.upstream_started(&ctx.req_id);
        }
        let request = prepare(&body, &model, cap).map_err(invalid_request)?;
        let upstream = client
            .post(
                EndpointKind::Messages,
                &request,
                false,
                ctx.traffic.clone(),
                ctx.session_id.as_deref(),
            )
            .await
            .map_err(upstream_error)?;
        let bytes = upstream.into_bytes().await.map_err(upstream_error)?;
        if let Some(traffic) = ctx.traffic.as_ref() {
            traffic.write_bytes("032-upstream-response-body.json", &bytes);
        }
        let value: serde_json::Value = serde_json::from_slice(&bytes).map_err(|error| {
            ProviderError::new(
                StatusCode::BAD_GATEWAY,
                ProviderErrorKind::Api,
                format!("CERN AI Gateway returned invalid JSON: {error}"),
            )
        })?;
        if let Some(monitor) = ctx.monitor.as_ref() {
            monitor.usage_updated(
                &ctx.req_id,
                value
                    .pointer("/usage/input_tokens")
                    .and_then(serde_json::Value::as_u64),
                value
                    .pointer("/usage/output_tokens")
                    .and_then(serde_json::Value::as_u64),
            );
        }
        Ok((StatusCode::OK, Json(value)).into_response())
    }
}

#[async_trait]
impl Provider for AigwProvider {
    fn name(&self) -> &'static str {
        "aigw"
    }

    fn supported_models(&self) -> Vec<String> {
        advertised_models()
    }

    fn cli(&self) -> &'static dyn CliHandlers {
        &AIGW_CLI
    }

    async fn handle_messages(&self, body: MessagesRequest, ctx: RequestContext) -> Response {
        let result = if body.stream {
            self.generate_anthropic_stream(body, ctx)
                .await
                .map(|generation| sse_response(generation.body))
        } else {
            self.buffered(body, ctx).await
        };
        result.unwrap_or_else(error_response)
    }

    async fn handle_count_tokens(&self, body: MessagesRequest, ctx: RequestContext) -> Response {
        let (model, _) = match self.resolve_for(&body) {
            Ok(resolved) => resolved,
            Err(error) => return error_response(error),
        };
        if let Some(monitor) = ctx.monitor.as_ref() {
            monitor.model_resolved(&ctx.req_id, &model);
        }
        let tokens = count_tokens::count_tokens(&body);
        if let Some(monitor) = ctx.monitor.as_ref() {
            monitor.usage_updated(&ctx.req_id, Some(tokens), None);
        }
        (
            StatusCode::OK,
            Json(CountTokensResponse {
                input_tokens: tokens,
            }),
        )
            .into_response()
    }

    async fn generate_anthropic_stream(
        &self,
        mut body: MessagesRequest,
        ctx: RequestContext,
    ) -> Result<Generation, ProviderError> {
        body.stream = true;
        Self::check_key()?;
        let (model, cap) = self.resolve_for(&body)?;
        let client = self.client()?;
        if let Some(monitor) = ctx.monitor.as_ref() {
            monitor.model_resolved(&ctx.req_id, &model);
            monitor.upstream_started(&ctx.req_id);
        }
        let request = prepare(&body, &model, cap).map_err(invalid_request)?;
        let upstream = client
            .post(
                EndpointKind::Messages,
                &request,
                true,
                ctx.traffic.clone(),
                ctx.session_id.as_deref(),
            )
            .await
            .map_err(upstream_error)?;
        let stream = messages::stream_body(
            upstream,
            ctx.monitor.clone(),
            ctx.req_id.clone(),
            ctx.traffic.clone(),
        );
        Ok(Generation {
            body: GenerationBody::LiveSse(stream),
            resolved_model: model,
        })
    }
}

fn invalid_request(error: impl std::fmt::Display) -> ProviderError {
    ProviderError::new(
        StatusCode::BAD_REQUEST,
        ProviderErrorKind::InvalidRequest,
        error.to_string(),
    )
}

fn upstream_error(error: OpenCodeError) -> ProviderError {
    let (status, kind) = match error.status {
        StatusCode::UNAUTHORIZED => (StatusCode::UNAUTHORIZED, ProviderErrorKind::Authentication),
        StatusCode::FORBIDDEN => (StatusCode::FORBIDDEN, ProviderErrorKind::Permission),
        StatusCode::TOO_MANY_REQUESTS => {
            (StatusCode::TOO_MANY_REQUESTS, ProviderErrorKind::RateLimit)
        }
        status if status.is_client_error() => (status, ProviderErrorKind::InvalidRequest),
        _ => (StatusCode::BAD_GATEWAY, ProviderErrorKind::Api),
    };
    let mut message = error.message.replace("OpenCode Go", "CERN AI Gateway");
    if error.status == StatusCode::BAD_GATEWAY && message.ends_with("request failed") {
        message = format!(
            "{message} (route: {}). Off-site the gateway needs the CERN SOCKS tunnel \
             (`socks status`) or the VPN.",
            route_description()
        );
    }
    let mut mapped = ProviderError::new(status, kind, message);
    mapped.retry_after = error.retry_after;
    mapped
}

fn error_response(error: ProviderError) -> Response {
    let response = json_error(error.status, error.error_type(), error.message);
    match error.retry_after {
        Some(retry_after) => ([(http::header::RETRY_AFTER, retry_after)], response).into_response(),
        None => response,
    }
}

fn sse_response(body: GenerationBody) -> Response {
    let body = match body {
        GenerationBody::BufferedSse(bytes) => Body::from(bytes),
        GenerationBody::LiveSse(body) => body,
    };
    (
        [
            (http::header::CONTENT_TYPE, "text/event-stream"),
            (http::header::CACHE_CONTROL, "no-cache"),
            (http::header::CONNECTION, "keep-alive"),
        ],
        body,
    )
        .into_response()
}

struct AigwCli;

impl CliHandlers for AigwCli {
    fn login(&self) -> anyhow::Result<()> {
        anyhow::bail!(
            "CERN AI Gateway uses an API key; create one at https://aigw.cern.ch/ui and set CCP_AIGW_API_KEY or AIGW_KEY"
        )
    }

    fn device(&self) -> anyhow::Result<()> {
        self.login()
    }

    fn status(&self) -> anyhow::Result<()> {
        println!("Base URL: {}", base_url());
        println!("Route: {}", route_description());
        match api_key() {
            Some(_) => println!("API key: configured"),
            None => anyhow::bail!("API key: not configured (set CCP_AIGW_API_KEY or AIGW_KEY)"),
        }
        Ok(())
    }

    fn logout(&self) -> anyhow::Result<()> {
        anyhow::bail!(
            "CERN AI Gateway keys live in the environment; unset CCP_AIGW_API_KEY or AIGW_KEY"
        )
    }
}

static AIGW_CLI: AigwCli = AigwCli;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_bare_and_prefixed_ids() {
        assert_eq!(
            resolve("glm-5.3-flash-int4"),
            Some(("glm-5.3-flash-int4".into(), 131_072))
        );
        assert_eq!(
            resolve("aigw/gpt-oss-20b"),
            Some(("gpt-oss-20b".into(), 8_192))
        );
        assert_eq!(resolve("gpt-6.3-astra"), None);
    }

    #[test]
    fn advertises_both_forms() {
        let models = advertised_models();
        assert!(models.contains(&"qwen3.8-27b-fp16".to_string()));
        assert!(models.contains(&"aigw/qwen3.8-27b-fp16".to_string()));
    }

    #[test]
    fn caps_output_tokens_per_model() {
        let body: MessagesRequest = serde_json::from_value(serde_json::json!({
            "model": "gpt-oss-20b",
            "max_tokens": 32000,
            "messages": [{"role": "user", "content": "hi"}]
        }))
        .unwrap();
        let value = prepare(&body, "gpt-oss-20b", 8_192).unwrap();
        assert_eq!(value["max_tokens"], 8_192);
        assert_eq!(value["model"], "gpt-oss-20b");
    }
}
