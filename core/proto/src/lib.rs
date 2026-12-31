//! tsclient-rs 的窄封装：连接选项装配、显式端口与 Android SRV 适配及传输主机校验。

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::sync::{Arc, OnceLock};
#[cfg(any(target_os = "android", test))]
use std::time::Duration;

#[cfg(any(target_os = "android", test))]
use hickory_resolver::TokioResolver;
#[cfg(any(target_os = "android", test))]
use hickory_resolver::config::{
    ConnectionConfig, NameServerConfig, ResolveHosts, ResolverConfig, ResolverOpts,
};
#[cfg(any(target_os = "android", test))]
use hickory_resolver::lookup::Lookup;
#[cfg(any(target_os = "android", test))]
use hickory_resolver::net::runtime::TokioRuntimeProvider;
#[cfg(any(target_os = "android", test))]
use hickory_resolver::proto::rr::RData;
#[cfg(target_os = "android")]
use parking_lot::Mutex;
use parking_lot::RwLock;
use server::{AddressError, ServerProfile, ServerTarget, normalize_host};
#[cfg(any(target_os = "android", test))]
use tsclient_rs::{AbortSignal, AddrResolver, Error as ProtocolError, ResolvedAddr, SrvRecord};
use tsclient_rs::{
    Client, ClientOptions, ClientTrace, Identity, Logger, Resolver, ResolverOptions, SrvLookupFn,
};

/// Android 在系统 DNS 列表为空或查询异常时使用的备用公共上游（含 IPv4 与 IPv6）。
pub const ANDROID_FALLBACK_DNS: &[IpAddr] = &[
    IpAddr::V4(Ipv4Addr::new(223, 5, 5, 5)),
    IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1)),
    IpAddr::V6(Ipv6Addr::new(0x2400, 0x3200, 0, 0, 0, 0, 0, 1)),
    IpAddr::V6(Ipv6Addr::new(0x2606, 0x4700, 0x4700, 0, 0, 0, 0, 0x1111)),
];

#[cfg(target_os = "android")]
const ANDROID_DNS_TIMEOUT: Duration = Duration::from_secs(2);

static ANDROID_DNS_SERVERS: OnceLock<RwLock<Vec<IpAddr>>> = OnceLock::new();

fn android_dns_store() -> &'static RwLock<Vec<IpAddr>> {
    ANDROID_DNS_SERVERS.get_or_init(|| RwLock::new(Vec::new()))
}

#[cfg(target_os = "android")]
struct CachedAndroidResolver {
    ips: Vec<IpAddr>,
    resolver: TokioResolver,
}

#[cfg(target_os = "android")]
static ANDROID_SYSTEM_RESOLVER: OnceLock<Mutex<Option<CachedAndroidResolver>>> = OnceLock::new();

#[cfg(target_os = "android")]
static ANDROID_FALLBACK_RESOLVER: OnceLock<Mutex<Option<TokioResolver>>> = OnceLock::new();

#[cfg(target_os = "android")]
fn clear_android_resolver_caches() {
    if let Some(cache) = ANDROID_SYSTEM_RESOLVER.get() {
        *cache.lock() = None;
    }
    if let Some(cache) = ANDROID_FALLBACK_RESOLVER.get() {
        *cache.lock() = None;
    }
}

fn is_usable_dns_ip(ip: IpAddr) -> bool {
    if ip.is_unspecified() || ip.is_multicast() {
        return false;
    }
    match ip {
        IpAddr::V4(_) => true,
        // 链路本地 IPv6（fe80::/10）没有有效作用域 ID 时无法路由，过滤掉以免拖慢解析。
        IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) != 0xfe80,
    }
}

/// 解析并保存由宿主网络栈同步过来的 DNS 服务器 IP 列表（仅 Android 生效）。
pub fn parse_dns_server_ips(servers: &[String]) -> Vec<IpAddr> {
    let mut parsed = Vec::new();
    for raw in servers {
        let trimmed = raw.trim();
        if let Ok(ip) = trimmed.parse::<IpAddr>()
            && is_usable_dns_ip(ip)
            && !parsed.contains(&ip)
        {
            parsed.push(ip);
        }
    }
    parsed
}

/// 更新 Android 当前活跃网络的 DNS 上游列表，并刷新解析器缓存。
pub fn set_android_dns_servers(servers: &[String]) {
    let parsed = parse_dns_server_ips(servers);
    let mut guard = android_dns_store().write();
    if *guard != parsed {
        tracing::info!(target: "proto", servers = ?parsed, "updated Android DNS servers");
        *guard = parsed;
    }
    drop(guard);
    #[cfg(target_os = "android")]
    clear_android_resolver_caches();
}

/// 读取当前记录的 Android DNS 上游列表。
pub fn android_dns_servers() -> Vec<IpAddr> {
    android_dns_store().read().clone()
}

#[derive(Debug, thiserror::Error)]
pub enum ConnectError {
    #[error(transparent)]
    Address(#[from] AddressError),

    #[error("file transfer host {actual} does not match session host {expected}")]
    TransferHostMismatch { expected: String, actual: String },

    #[error("{0}")]
    Protocol(String),
}

#[cfg(any(target_os = "android", test))]
enum DnsQueryError {
    NoRecords,
    Aborted(String),
    Failed(String),
}

#[cfg(any(target_os = "android", test))]
#[cfg_attr(test, derive(Debug))]
enum DnsFallbackError {
    Aborted(String),
    Failed(String),
}

/// Android Bionic `getaddrinfo()` 按 RFC 952/1123 拒绝含下划线 `_` 的多标签域名
/// （如 Cloudflare Proxy 生成的 `_dc-srv.<hash>._ts3._udp.<domain>`），需在 Android 侧预先解析为 IP；
/// 单标签含下划线裸昵称不走公网 DNS 预解析。
#[cfg(any(target_os = "android", test))]
fn needs_android_ip_resolution(host: &str) -> bool {
    host.contains('_') && host.contains('.') && host.parse::<IpAddr>().is_err()
}

/// 当注入的系统 DNS 列表非空且全为 IPv6 时优先 IPv6，否则优先 IPv4。
#[cfg(any(target_os = "android", test))]
fn should_prefer_ipv6(system_dns: &[IpAddr]) -> bool {
    !system_dns.is_empty() && system_dns.iter().all(IpAddr::is_ipv6)
}

#[cfg(any(target_os = "android", test))]
fn abort_reason(signal: Option<&AbortSignal>) -> Option<String> {
    let sig = signal?;
    sig.is_aborted()
        .then(|| sig.reason().unwrap_or_else(|| "aborted".to_string()))
}

#[cfg(any(target_os = "android", test))]
fn map_srv_records(lookup: Lookup) -> Vec<SrvRecord> {
    lookup
        .answers()
        .iter()
        .filter_map(|record| {
            let RData::SRV(srv) = &record.data else {
                return None;
            };
            if srv.port == 0 {
                return None;
            }
            let target = srv.target.to_string();
            let name = target.trim_end_matches('.');
            if name.is_empty() {
                return None;
            }
            Some(SrvRecord {
                name: name.to_string(),
                port: srv.port,
                priority: srv.priority,
                weight: srv.weight,
            })
        })
        .collect()
}

#[cfg(any(target_os = "android", test))]
async fn query_srv_with_abort(
    resolver: &TokioResolver,
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, DnsQueryError> {
    if let Some(reason) = abort_reason(signal) {
        return Err(DnsQueryError::Aborted(reason));
    }

    let fut = resolver.srv_lookup(name.to_string());
    let outcome = match signal {
        Some(sig) => {
            tokio::select! {
                biased;
                _ = sig.wait_for_abort() => {
                    return Err(DnsQueryError::Aborted(
                        sig.reason().unwrap_or_else(|| "aborted".to_string()),
                    ));
                }
                res = fut => res,
            }
        }
        None => fut.await,
    };

    match outcome {
        Ok(lookup) => Ok(map_srv_records(lookup)),
        Err(err) if err.is_no_records_found() => Err(DnsQueryError::NoRecords),
        Err(err) => Err(DnsQueryError::Failed(err.to_string())),
    }
}

#[cfg(any(target_os = "android", test))]
fn map_ipv4_records(lookup: Lookup) -> Vec<IpAddr> {
    lookup
        .answers()
        .iter()
        .filter_map(|record| match record.data {
            RData::A(a) => Some(IpAddr::V4(a.0)),
            _ => None,
        })
        .collect()
}

#[cfg(any(target_os = "android", test))]
fn map_ipv6_records(lookup: Lookup) -> Vec<IpAddr> {
    lookup
        .answers()
        .iter()
        .filter_map(|record| match record.data {
            RData::AAAA(aaaa) => Some(IpAddr::V6(aaaa.0)),
            _ => None,
        })
        .collect()
}

#[cfg(any(target_os = "android", test))]
async fn query_ip_with_abort(
    resolver: &TokioResolver,
    host: &str,
    prefer_ipv6: bool,
    signal: Option<&AbortSignal>,
) -> Result<Vec<IpAddr>, DnsQueryError> {
    if let Some(reason) = abort_reason(signal) {
        return Err(DnsQueryError::Aborted(reason));
    }

    let fut = async {
        tokio::join!(
            resolver.ipv4_lookup(host.to_string()),
            resolver.ipv6_lookup(host.to_string()),
        )
    };
    let (v4_res, v6_res) = match signal {
        Some(sig) => {
            tokio::select! {
                biased;
                _ = sig.wait_for_abort() => {
                    return Err(DnsQueryError::Aborted(
                        sig.reason().unwrap_or_else(|| "aborted".to_string()),
                    ));
                }
                res = fut => res,
            }
        }
        None => fut.await,
    };

    let (mut v4_ips, v4_err) = match v4_res {
        Ok(lookup) => (map_ipv4_records(lookup), None),
        Err(err) if err.is_no_records_found() => (Vec::new(), None),
        Err(err) => (Vec::new(), Some(err.to_string())),
    };
    let (mut v6_ips, v6_err) = match v6_res {
        Ok(lookup) => (map_ipv6_records(lookup), None),
        Err(err) if err.is_no_records_found() => (Vec::new(), None),
        Err(err) => (Vec::new(), Some(err.to_string())),
    };

    let mut ips = Vec::with_capacity(v4_ips.len() + v6_ips.len());
    if prefer_ipv6 {
        ips.append(&mut v6_ips);
        ips.append(&mut v4_ips);
    } else {
        ips.append(&mut v4_ips);
        ips.append(&mut v6_ips);
    }

    if !ips.is_empty() {
        return Ok(ips);
    }

    match (v4_err, v6_err) {
        (None, None) => Err(DnsQueryError::NoRecords),
        (Some(err), None) | (None, Some(err)) => Err(DnsQueryError::Failed(err)),
        (Some(v4), Some(v6)) => Err(DnsQueryError::Failed(format!("A: {v4}; AAAA: {v6}"))),
    }
}

#[cfg(any(target_os = "android", test))]
fn build_upstream_resolver(
    upstreams: &[(IpAddr, u16)],
    timeout: Duration,
    use_tcp: bool,
) -> Result<TokioResolver, String> {
    let name_servers: Vec<NameServerConfig> = upstreams
        .iter()
        .copied()
        .map(|(ip, port)| {
            let mut udp = ConnectionConfig::udp();
            udp.port = port;
            let mut connections = vec![udp];
            if use_tcp {
                let mut tcp = ConnectionConfig::tcp();
                tcp.port = port;
                connections.push(tcp);
            }
            // trust_negative_responses=false 允许首个系统 DNS 返回误判 NXDOMAIN 时继续尝试其余系统 DNS。
            NameServerConfig::new(ip, false, connections)
        })
        .collect();
    let config = ResolverConfig::from_parts(None, Vec::new(), name_servers);
    let mut opts = ResolverOpts::default();
    opts.timeout = timeout;
    // hickory-resolver 的 attempts 表示失败后的重试次数；设为 0 以限制单次解析严格为一轮超时预算。
    opts.attempts = 0;
    opts.use_hosts_file = ResolveHosts::Never;
    TokioResolver::builder_with_config(config, TokioRuntimeProvider::default())
        .with_options(opts)
        .build()
        .map_err(|err| err.to_string())
}

#[cfg(any(target_os = "android", test))]
async fn query_srv_with_fallback(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    if let Some(resolver) = primary {
        match query_srv_with_abort(resolver, name, signal).await {
            Ok(records) => return Ok(records),
            Err(DnsQueryError::NoRecords) => return Ok(Vec::new()),
            Err(DnsQueryError::Aborted(reason)) => return Err(ProtocolError::Teamspeak(reason)),
            Err(DnsQueryError::Failed(err)) => {
                tracing::warn!(
                    target: "proto",
                    query = %name,
                    error = %err,
                    "system DNS SRV lookup failed; retrying fallback upstreams"
                );
            }
        }
    } else {
        tracing::warn!(
            target: "proto",
            query = %name,
            fallback = ?ANDROID_FALLBACK_DNS,
            "Android system DNS list is empty; using fallback public upstreams for SRV lookup"
        );
    }

    match query_srv_with_abort(fallback, name, signal).await {
        Ok(records) => Ok(records),
        Err(DnsQueryError::NoRecords) => Ok(Vec::new()),
        Err(DnsQueryError::Aborted(reason)) => Err(ProtocolError::Teamspeak(reason)),
        Err(DnsQueryError::Failed(err)) => {
            tracing::warn!(
                target: "proto",
                query = %name,
                error = %err,
                "fallback DNS SRV lookup failed"
            );
            Err(ProtocolError::Teamspeak(err))
        }
    }
}

#[cfg(any(target_os = "android", test))]
async fn query_ip_with_fallback(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    host: &str,
    prefer_ipv6: bool,
    signal: Option<&AbortSignal>,
) -> Result<Vec<IpAddr>, DnsFallbackError> {
    if let Some(resolver) = primary {
        match query_ip_with_abort(resolver, host, prefer_ipv6, signal).await {
            Ok(ips) => return Ok(ips),
            Err(DnsQueryError::NoRecords) => return Ok(Vec::new()),
            Err(DnsQueryError::Aborted(reason)) => return Err(DnsFallbackError::Aborted(reason)),
            Err(DnsQueryError::Failed(err)) => {
                tracing::warn!(
                    target: "proto",
                    host = %host,
                    error = %err,
                    "system DNS A/AAAA lookup failed for underscore host; retrying fallback upstreams"
                );
            }
        }
    } else {
        tracing::warn!(
            target: "proto",
            host = %host,
            fallback = ?ANDROID_FALLBACK_DNS,
            "Android system DNS list is empty; using fallback public upstreams for A/AAAA lookup"
        );
    }

    match query_ip_with_abort(fallback, host, prefer_ipv6, signal).await {
        Ok(ips) => Ok(ips),
        Err(DnsQueryError::NoRecords) => Ok(Vec::new()),
        Err(DnsQueryError::Aborted(reason)) => Err(DnsFallbackError::Aborted(reason)),
        Err(DnsQueryError::Failed(err)) => Err(DnsFallbackError::Failed(err)),
    }
}

#[cfg(any(target_os = "android", test))]
enum TargetIpOutcome {
    Resolved(IpAddr),
    NoRecords,
    Failed,
}

#[cfg(any(target_os = "android", test))]
async fn resolve_android_target_ip(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    host: &str,
    prefer_ipv6: bool,
    signal: Option<&AbortSignal>,
) -> Result<TargetIpOutcome, ProtocolError> {
    match query_ip_with_fallback(primary, fallback, host, prefer_ipv6, signal).await {
        Ok(ips) => Ok(match ips.into_iter().next() {
            Some(ip) => TargetIpOutcome::Resolved(ip),
            None => TargetIpOutcome::NoRecords,
        }),
        Err(DnsFallbackError::Aborted(reason)) => Err(ProtocolError::Teamspeak(reason)),
        Err(DnsFallbackError::Failed(err)) => {
            tracing::warn!(
                target: "proto",
                host = %host,
                error = %err,
                "fallback DNS A/AAAA lookup failed for underscore host"
            );
            Ok(TargetIpOutcome::Failed)
        }
    }
}

#[cfg(any(target_os = "android", test))]
async fn resolve_android_srv_targets(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    mut records: Vec<SrvRecord>,
    prefer_ipv6: bool,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    for record in &mut records {
        if !needs_android_ip_resolution(&record.name) {
            continue;
        }
        match resolve_android_target_ip(primary, fallback, &record.name, prefer_ipv6, signal)
            .await?
        {
            TargetIpOutcome::Resolved(ip) => record.name = ip.to_string(),
            TargetIpOutcome::NoRecords => {}
            TargetIpOutcome::Failed => break,
        }
    }
    Ok(records)
}

#[cfg(any(target_os = "android", test))]
async fn rewrite_underscore_resolved_addrs(
    primary: Option<&TokioResolver>,
    fallback: &TokioResolver,
    mut addrs: Vec<ResolvedAddr>,
    prefer_ipv6: bool,
    signal: Option<&AbortSignal>,
) -> Result<Vec<ResolvedAddr>, ProtocolError> {
    // tsclient-rs 仅拨号 addrs.first()；按需解析至首个可用候选即短路，避免多条 SRV 串行耗尽解析预算。
    for idx in 0..addrs.len() {
        let Ok(target) = server::parse_address(&addrs[idx].addr) else {
            continue;
        };
        if !needs_android_ip_resolution(&target.host) {
            if idx > 0 {
                let usable = addrs.remove(idx);
                addrs.insert(0, usable);
            }
            break;
        }
        match resolve_android_target_ip(primary, fallback, &target.host, prefer_ipv6, signal)
            .await?
        {
            TargetIpOutcome::Resolved(ip) => {
                addrs[idx].addr = server::join_host_port(&ip.to_string(), target.port);
                if idx > 0 {
                    let resolved = addrs.remove(idx);
                    addrs.insert(0, resolved);
                }
                break;
            }
            TargetIpOutcome::NoRecords => {}
            TargetIpOutcome::Failed => break,
        }
    }
    Ok(addrs)
}

#[cfg(target_os = "android")]
fn android_system_resolver() -> Option<TokioResolver> {
    let ips = android_dns_servers();
    if ips.is_empty() {
        return None;
    }
    let cache = ANDROID_SYSTEM_RESOLVER.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock();
    if let Some(cached) = guard.as_ref()
        && cached.ips == ips
    {
        return Some(cached.resolver.clone());
    }
    let upstreams: Vec<(IpAddr, u16)> = ips.iter().copied().map(|ip| (ip, 53)).collect();
    let resolver = match build_upstream_resolver(&upstreams, ANDROID_DNS_TIMEOUT, true) {
        Ok(resolver) => resolver,
        Err(err) => {
            tracing::warn!(
                target: "proto",
                servers = ?ips,
                error = %err,
                "failed to build Android system DNS resolver; falling back to public upstreams"
            );
            return None;
        }
    };
    *guard = Some(CachedAndroidResolver {
        ips,
        resolver: resolver.clone(),
    });
    Some(resolver)
}

#[cfg(target_os = "android")]
fn android_fallback_resolver() -> Result<TokioResolver, String> {
    let cache = ANDROID_FALLBACK_RESOLVER.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock();
    if let Some(resolver) = guard.as_ref() {
        return Ok(resolver.clone());
    }
    let upstreams: Vec<(IpAddr, u16)> = ANDROID_FALLBACK_DNS
        .iter()
        .copied()
        .map(|ip| (ip, 53))
        .collect();
    let resolver = build_upstream_resolver(&upstreams, ANDROID_DNS_TIMEOUT, true)?;
    *guard = Some(resolver.clone());
    Ok(resolver)
}

#[cfg(target_os = "android")]
async fn lookup_android_srv(
    name: &str,
    signal: Option<&AbortSignal>,
) -> Result<Vec<SrvRecord>, ProtocolError> {
    let primary = android_system_resolver();
    let fallback = android_fallback_resolver().map_err(ProtocolError::Teamspeak)?;
    let records = query_srv_with_fallback(primary.as_ref(), &fallback, name, signal).await?;
    // 仅 _tsdns._tcp. 在 Resolver 内部直接 TCP 拨号，需在此预解析下划线目标；
    // _ts3._udp. 统一交由 AndroidResolver::resolve 单次按需改写，避免失败时重复查询。
    if !name.to_ascii_lowercase().starts_with("_tsdns._tcp.") {
        return Ok(records);
    }
    let prefer_ipv6 = should_prefer_ipv6(&android_dns_servers());
    resolve_android_srv_targets(primary.as_ref(), &fallback, records, prefer_ipv6, signal).await
}

#[cfg(any(target_os = "android", test))]
struct AndroidResolver {
    inner: Resolver,
    #[cfg(test)]
    test_upstreams: Option<(Option<TokioResolver>, TokioResolver, bool)>,
}

#[cfg(target_os = "android")]
impl AndroidResolver {
    fn new(inner: Resolver) -> Self {
        Self {
            inner,
            #[cfg(test)]
            test_upstreams: None,
        }
    }
}

#[cfg(test)]
impl AndroidResolver {
    fn with_upstreams(
        inner: Resolver,
        primary: Option<TokioResolver>,
        fallback: TokioResolver,
        prefer_ipv6: bool,
    ) -> Self {
        Self {
            inner,
            test_upstreams: Some((primary, fallback, prefer_ipv6)),
        }
    }
}

#[cfg(any(target_os = "android", test))]
#[async_trait::async_trait]
impl AddrResolver for AndroidResolver {
    async fn resolve(
        &self,
        addr: &str,
        signal: Option<&AbortSignal>,
    ) -> Result<Vec<ResolvedAddr>, ProtocolError> {
        let addrs = self.inner.resolve(addr, signal).await?;
        let first_needs_rewrite = addrs
            .first()
            .and_then(|entry| server::parse_address(&entry.addr).ok())
            .is_some_and(|target| needs_android_ip_resolution(&target.host));
        if !first_needs_rewrite {
            return Ok(addrs);
        }
        #[cfg(test)]
        if let Some((primary, fallback, prefer_ipv6)) = &self.test_upstreams {
            return rewrite_underscore_resolved_addrs(
                primary.as_ref(),
                fallback,
                addrs,
                *prefer_ipv6,
                signal,
            )
            .await;
        }
        #[cfg(target_os = "android")]
        {
            let prefer_ipv6 = should_prefer_ipv6(&android_dns_servers());
            let primary = android_system_resolver();
            let fallback = android_fallback_resolver().map_err(ProtocolError::Teamspeak)?;
            rewrite_underscore_resolved_addrs(
                primary.as_ref(),
                &fallback,
                addrs,
                prefer_ipv6,
                signal,
            )
            .await
        }
        #[cfg(not(target_os = "android"))]
        {
            Ok(addrs)
        }
    }
}

/// 构造 SRV 解析回调：
/// - 显式端口（全平台）：返回空结果跳过全部 SRV，保留 `tsclient-rs` 的直连 41144 TSDNS 与直连 `host:port`。
/// - 非显式端口（Android）：经 `ConnectivityManager` 注入的系统 DNS 查询，失败时回退内置公共 DNS。
/// - 非显式端口（桌面三端）：返回 `None`，完全交由 `tsclient-rs` 默认系统 SRV 解析处理。
fn build_srv_lookup(explicit_port: bool) -> Option<SrvLookupFn> {
    if explicit_port {
        return Some(Arc::new(|_name, _signal| {
            Box::pin(async { Ok(Vec::new()) })
        }));
    }
    #[cfg(target_os = "android")]
    {
        Some(Arc::new(|name, signal| {
            Box::pin(async move { lookup_android_srv(&name, signal.as_ref()).await })
        }))
    }
    #[cfg(not(target_os = "android"))]
    {
        None
    }
}

fn build_resolver(
    profile: &ServerProfile,
    http_client: Option<reqwest::Client>,
) -> Result<Resolver, ConnectError> {
    Resolver::with_options(ResolverOptions {
        nickname_lookup: true,
        resolve_srv: build_srv_lookup(profile.has_explicit_port()),
        http_client,
        ..ResolverOptions::default()
    })
    .map_err(|err| ConnectError::Protocol(err.to_string()))
}

/// 用档案构造协议库的建连参数，复用 `tsclient-rs` 的 Nickname、SRV、TSDNS 与双栈解析。
pub fn client_options(
    profile: &ServerProfile,
    logger: Arc<dyn Logger>,
    http_client: Option<reqwest::Client>,
) -> Result<ClientOptions, ConnectError> {
    let resolver = build_resolver(profile, http_client)?;
    #[cfg(target_os = "android")]
    let resolver = AndroidResolver::new(resolver);
    Ok(ClientOptions {
        logger,
        resolver: Some(Box::new(resolver)),
        reconnect: None,
        nickname_lookup: true,
        server_password: profile.server_password.clone(),
        default_channel: profile.default_channel.clone(),
        default_channel_password: profile.default_channel_password.clone(),
        privilege_key: profile.privilege_key.clone(),
        meta_data: profile.meta_data.clone(),
        ..ClientOptions::default()
    })
}

/// 构造待建连的协议客户端；地址解析与双栈建连由 `tsclient-rs` 在 `connect` 阶段执行。
pub fn client(
    identity: Identity,
    profile: &ServerProfile,
    nickname: &str,
    logger: Arc<dyn Logger>,
    http_client: Option<reqwest::Client>,
) -> Result<Client, ConnectError> {
    client_with_trace(identity, profile, nickname, logger, http_client, None)
}

/// 构造待建连的协议客户端并附加可选生命周期追踪钩子，供协议探测工具复用主建连装配路径。
pub fn client_with_trace(
    identity: Identity,
    profile: &ServerProfile,
    nickname: &str,
    logger: Arc<dyn Logger>,
    http_client: Option<reqwest::Client>,
    trace: Option<ClientTrace>,
) -> Result<Client, ConnectError> {
    let target = profile.target()?;
    let mut options = client_options(profile, logger, http_client)?;
    options.trace = trace;
    Client::new(identity, target.authority(), nickname.to_string(), options)
        .map_err(|err| ConnectError::Protocol(err.to_string()))
}

/// 文件传输主机必须与会话主机一致，端口由服务器下发。
pub fn check_transfer_host(target: &ServerTarget, host: &str) -> Result<(), ConnectError> {
    let expected = normalize_host(&target.host);
    let actual = normalize_host(host);
    if expected == actual {
        return Ok(());
    }
    if let (Ok(expected_ip), Ok(actual_ip)) = (expected.parse::<IpAddr>(), actual.parse::<IpAddr>())
        && expected_ip == actual_ip
    {
        return Ok(());
    }
    Err(ConnectError::TransferHostMismatch { expected, actual })
}

#[cfg(test)]
mod tests {
    use super::*;
    use server::ServerRegistry;
    use std::net::SocketAddr;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Instant;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, UdpSocket};
    use tsclient_rs::ResolveSource;

    fn profile(address: &str) -> ServerProfile {
        ServerRegistry::new()
            .register("home", address)
            .expect("the profile should be registrable")
    }

    fn encode_dns_name(name: &str) -> Vec<u8> {
        let mut out = Vec::new();
        for label in name.trim_end_matches('.').split('.') {
            out.push(label.len() as u8);
            out.extend_from_slice(label.as_bytes());
        }
        out.push(0);
        out
    }

    enum MockDnsAnswer {
        Srv {
            priority: u16,
            weight: u16,
            port: u16,
            target: String,
        },
        HostIps {
            a: Option<Ipv4Addr>,
            aaaa: Option<Ipv6Addr>,
        },
        NoDataADropAaaa,
        NxDomain,
        Drop,
    }

    async fn spawn_mock_srv_dns(
        answer: MockDnsAnswer,
    ) -> (SocketAddr, Arc<AtomicUsize>, tokio::task::JoinHandle<()>) {
        let socket = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let addr = socket.local_addr().unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_ref = Arc::clone(&calls);
        let handle = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            while let Ok((len, peer)) = socket.recv_from(&mut buf).await {
                calls_ref.fetch_add(1, Ordering::SeqCst);
                if len < 12 {
                    continue;
                }
                let mut pos = 12;
                while pos < len && buf[pos] != 0 {
                    pos = pos.saturating_add(1 + buf[pos] as usize);
                }
                let question_end = pos + 1 + 4;
                if question_end > len {
                    continue;
                }
                let qtype = u16::from_be_bytes([buf[pos + 1], buf[pos + 2]]);
                match &answer {
                    MockDnsAnswer::Drop => continue,
                    MockDnsAnswer::NoDataADropAaaa => {
                        if qtype == 28 {
                            continue;
                        }
                        let mut resp = Vec::with_capacity(question_end);
                        resp.extend_from_slice(&buf[..2]);
                        // QR=1, RD=1, RA=1, NOERROR with 0 answers (NODATA)
                        resp.extend_from_slice(&[0x81, 0x80]);
                        resp.extend_from_slice(&[0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&buf[12..question_end]);
                        let _ = socket.send_to(&resp, peer).await;
                    }
                    MockDnsAnswer::NxDomain => {
                        let mut resp = Vec::with_capacity(question_end);
                        resp.extend_from_slice(&buf[..2]);
                        // QR=1, RD=1, RA=1, RCODE=3 (NXDOMAIN)
                        resp.extend_from_slice(&[0x81, 0x83]);
                        resp.extend_from_slice(&[0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&buf[12..question_end]);
                        let _ = socket.send_to(&resp, peer).await;
                    }
                    MockDnsAnswer::HostIps { a, aaaa } => {
                        let mut resp = Vec::with_capacity(question_end + 32);
                        resp.extend_from_slice(&buf[..2]);
                        resp.extend_from_slice(&[0x81, 0x80]);
                        match (qtype, a, aaaa) {
                            (1, Some(v4), _) => {
                                resp.extend_from_slice(&[
                                    0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
                                ]);
                                resp.extend_from_slice(&buf[12..question_end]);
                                resp.extend_from_slice(&[0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01]);
                                resp.extend_from_slice(&[0x00, 0x00, 0x00, 0x00, 0x00, 0x04]);
                                resp.extend_from_slice(&v4.octets());
                            }
                            (28, _, Some(v6)) => {
                                resp.extend_from_slice(&[
                                    0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
                                ]);
                                resp.extend_from_slice(&buf[12..question_end]);
                                resp.extend_from_slice(&[0xC0, 0x0C, 0x00, 0x1C, 0x00, 0x01]);
                                resp.extend_from_slice(&[0x00, 0x00, 0x00, 0x00, 0x00, 0x10]);
                                resp.extend_from_slice(&v6.octets());
                            }
                            _ => {
                                // NOERROR with 0 answers (NODATA).
                                resp.extend_from_slice(&[
                                    0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                                ]);
                                resp.extend_from_slice(&buf[12..question_end]);
                            }
                        }
                        let _ = socket.send_to(&resp, peer).await;
                    }
                    MockDnsAnswer::Srv {
                        priority,
                        weight,
                        port,
                        target,
                    } => {
                        let encoded_target = encode_dns_name(target);
                        let rdlen = (6 + encoded_target.len()) as u16;
                        let mut resp = Vec::with_capacity(question_end + 12 + rdlen as usize);
                        resp.extend_from_slice(&buf[..2]);
                        resp.extend_from_slice(&[0x81, 0x80]);
                        resp.extend_from_slice(&[0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&buf[12..question_end]);
                        // Pointer to QNAME, TYPE SRV (33), CLASS IN (1), TTL 0
                        resp.extend_from_slice(&[0xC0, 0x0C, 0x00, 0x21, 0x00, 0x01]);
                        resp.extend_from_slice(&[0x00, 0x00, 0x00, 0x00]);
                        resp.extend_from_slice(&rdlen.to_be_bytes());
                        resp.extend_from_slice(&priority.to_be_bytes());
                        resp.extend_from_slice(&weight.to_be_bytes());
                        resp.extend_from_slice(&port.to_be_bytes());
                        resp.extend_from_slice(&encoded_target);
                        let _ = socket.send_to(&resp, peer).await;
                    }
                }
            }
        });
        (addr, calls, handle)
    }

    #[test]
    fn parse_dns_server_ips_filters_link_local_and_dedups() {
        let parsed = parse_dns_server_ips(&[
            "fe80::667:61ff:feb4:1b18%wlan0".into(),
            "fe80::1".into(),
            "0.0.0.0".into(),
            "223.6.6.6".into(),
            " 223.6.6.6 ".into(),
            "119.29.29.29".into(),
            "2400:3200::1".into(),
        ]);
        assert_eq!(
            parsed,
            vec![
                IpAddr::V4(Ipv4Addr::new(223, 6, 6, 6)),
                IpAddr::V4(Ipv4Addr::new(119, 29, 29, 29)),
                IpAddr::V6("2400:3200::1".parse().unwrap()),
            ]
        );
    }

    #[test]
    fn transfer_host_must_match_session_host_for_domain_ipv4_and_ipv6() {
        let domain_target = ServerTarget {
            host: "ts.example.com".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&domain_target, "TS.Example.COM.").is_ok());
        assert!(matches!(
            check_transfer_host(&domain_target, "evil.net"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));

        let ipv4_target = ServerTarget {
            host: "203.0.113.10".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&ipv4_target, "203.0.113.10").is_ok());
        assert!(matches!(
            check_transfer_host(&ipv4_target, "203.0.113.11"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));

        let ipv6_target = ServerTarget {
            host: "2001:db8::1".into(),
            port: 9987,
        };
        assert!(check_transfer_host(&ipv6_target, "[2001:db8::1]").is_ok());
        assert!(
            check_transfer_host(&ipv6_target, "2001:0DB8:0000:0000:0000:0000:0000:0001").is_ok()
        );
        assert!(matches!(
            check_transfer_host(&ipv6_target, "2001:db8::2"),
            Err(ConnectError::TransferHostMismatch { .. })
        ));
    }

    #[test]
    fn client_options_enables_nickname_lookup_and_forwards_optional_fields() {
        let mut prof = profile("ts.example.com:9987");
        prof.server_password = Some("plain-server-pw".into());
        prof.default_channel = Some("Lobby".into());
        prof.default_channel_password = Some("plain-channel-pw".into());
        prof.privilege_key = Some("priv-key".into());
        prof.meta_data = Some("meta=1".into());
        prof.version = Some("FlSpeak-Custom".into());
        prof.platform = Some("macOS".into());

        let options = client_options(&prof, Arc::new(tsclient_rs::noopLogger), None).unwrap();
        assert!(options.reconnect.is_none());
        assert!(options.resolver.is_some());
        assert!(options.nickname_lookup);
        assert_eq!(options.server_password.as_deref(), Some("plain-server-pw"));
        assert_eq!(options.default_channel.as_deref(), Some("Lobby"));
        assert_eq!(
            options.default_channel_password.as_deref(),
            Some("plain-channel-pw")
        );
        assert_eq!(options.privilege_key.as_deref(), Some("priv-key"));
        assert_eq!(options.meta_data.as_deref(), Some("meta=1"));
        assert!(options.client_version.is_none());
    }

    #[test]
    fn client_accepts_bare_nickname_official_domain_and_ipv6_profiles() {
        let identity = tsclient_rs::generate_identity_sync(0).unwrap();
        for addr in [
            "myclan",
            "voice.teamspeak.com",
            "[::1]:9987",
            "[2001:0db8::1]:10005",
        ] {
            let prof = profile(addr);
            assert!(
                client(
                    identity.clone(),
                    &prof,
                    "FlSpeak",
                    Arc::new(tsclient_rs::noopLogger),
                    None,
                )
                .is_ok(),
                "{addr}"
            );
        }
    }

    #[tokio::test]
    async fn bare_nickname_resolves_through_tsclient_resolver() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server_task = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut req = [0u8; 1024];
            let n = stream.read(&mut req).await.unwrap();
            let text = String::from_utf8_lossy(&req[..n]);
            assert!(text.starts_with("GET /lookup?name=myclan "));
            let body = "203.0.113.10:10020\n";
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
            stream.write_all(resp.as_bytes()).await.unwrap();
        });

        let http_client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(3))
            .build()
            .unwrap();
        let resolver = Resolver::with_options(ResolverOptions {
            nickname_lookup: true,
            nickname_service: Some(format!("http://{addr}/lookup")),
            http_client: Some(http_client),
            ..ResolverOptions::default()
        })
        .unwrap();

        let prof = profile("myclan");
        let target = prof.target().unwrap();
        let resolved = resolver.resolve(&target.authority(), None).await.unwrap();
        assert_eq!(resolved[0].addr, "203.0.113.10:10020");
        server_task.await.unwrap();
    }

    #[tokio::test]
    async fn explicit_port_skips_all_srv_lookups_and_resolves_direct_host_port() {
        let explicit_custom = profile("ts.example.com:10005");
        assert!(explicit_custom.has_explicit_port());
        let explicit_default = profile("ts.example.com:9987");
        assert!(explicit_default.has_explicit_port());

        let lookup = build_srv_lookup(true).expect("explicit port must install empty SRV lookup");
        for query in [
            "_ts3._udp.ts.example.com",
            "_tsdns._tcp.ts.example.com",
            "_tsdns._tcp.example.com",
        ] {
            let records = lookup(query.to_string(), None).await.unwrap();
            assert!(records.is_empty(), "expected no SRV records for {query}");
        }

        for addr in ["localhost:10005", "localhost:9987"] {
            let prof = profile(addr);
            assert!(prof.has_explicit_port());
            let resolver = build_resolver(&prof, None).unwrap();
            let resolved = resolver
                .resolve(&prof.target().unwrap().authority(), None)
                .await
                .unwrap();
            assert_eq!(resolved.len(), 1);
            assert_eq!(resolved[0].addr, addr);
            assert_eq!(
                resolved[0].source.as_deref(),
                Some(ResolveSource::Direct.as_str())
            );
        }
    }

    #[test]
    fn implicit_port_uses_platform_srv_strategy() {
        let implicit = profile("ts.example.com");
        assert!(!implicit.has_explicit_port());

        #[cfg(not(target_os = "android"))]
        assert!(build_srv_lookup(implicit.has_explicit_port()).is_none());

        #[cfg(target_os = "android")]
        assert!(build_srv_lookup(implicit.has_explicit_port()).is_some());
    }

    #[tokio::test]
    async fn android_srv_uses_injected_dns_and_falls_back_only_on_transport_error() {
        let (primary_ok_addr, primary_ok_calls, primary_ok_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Srv {
                priority: 10,
                weight: 5,
                port: 10010,
                target: "primary.example.test.".into(),
            })
            .await;
        let (fallback_addr, fallback_calls, fallback_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Srv {
                priority: 10,
                weight: 5,
                port: 10020,
                target: "fallback.example.test.".into(),
            })
            .await;
        let fallback = build_upstream_resolver(
            &[(fallback_addr.ip(), fallback_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        // 1. Primary succeeds: fallback is not queried.
        let primary_ok = build_upstream_resolver(
            &[(primary_ok_addr.ip(), primary_ok_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let records = query_srv_with_fallback(
            Some(&primary_ok),
            &fallback,
            "_ts3._udp.ok.example.test",
            None,
        )
        .await
        .unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].name, "primary.example.test");
        assert_eq!(records[0].port, 10010);
        assert_eq!(primary_ok_calls.load(Ordering::SeqCst), 1);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 0);

        // 2. Primary returns authoritative NXDOMAIN: returns empty without touching fallback.
        let (primary_nx_addr, primary_nx_calls, primary_nx_task) =
            spawn_mock_srv_dns(MockDnsAnswer::NxDomain).await;
        let primary_nx = build_upstream_resolver(
            &[(primary_nx_addr.ip(), primary_nx_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let empty = query_srv_with_fallback(
            Some(&primary_nx),
            &fallback,
            "_ts3._udp.missing.example.test",
            None,
        )
        .await
        .unwrap();
        assert!(empty.is_empty());
        assert_eq!(primary_nx_calls.load(Ordering::SeqCst), 1);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 0);

        // 3. Primary drops packets (timeout): retries fallback upstream.
        let (primary_drop_addr, _, primary_drop_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let primary_drop = build_upstream_resolver(
            &[(primary_drop_addr.ip(), primary_drop_addr.port())],
            Duration::from_millis(150),
            false,
        )
        .unwrap();
        let retried = query_srv_with_fallback(
            Some(&primary_drop),
            &fallback,
            "_ts3._udp.retry.example.test",
            None,
        )
        .await
        .unwrap();
        assert_eq!(retried.len(), 1);
        assert_eq!(retried[0].name, "fallback.example.test");
        assert_eq!(retried[0].port, 10020);
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 1);

        // 4. Empty injected DNS list: queries fallback directly.
        let direct_fallback =
            query_srv_with_fallback(None, &fallback, "_ts3._udp.empty-list.example.test", None)
                .await
                .unwrap();
        assert_eq!(direct_fallback[0].name, "fallback.example.test");
        assert_eq!(fallback_calls.load(Ordering::SeqCst), 2);

        primary_ok_task.abort();
        primary_nx_task.abort();
        primary_drop_task.abort();
        fallback_task.abort();
    }

    #[tokio::test]
    async fn android_srv_resolves_underscore_target_to_ip_and_preserves_normal_host() {
        let (dual_addr, dual_calls, dual_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: Some(Ipv4Addr::new(203, 0, 113, 42)),
            aaaa: Some("2001:db8::42".parse().unwrap()),
        })
        .await;
        let (v6_addr, _, v6_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: None,
            aaaa: Some("2001:db8::99".parse().unwrap()),
        })
        .await;
        let (drop_addr, _, drop_task) = spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let (nx_addr, _, nx_task) = spawn_mock_srv_dns(MockDnsAnswer::NxDomain).await;
        let (fb_addr, fb_calls, fb_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: Some(Ipv4Addr::new(198, 51, 100, 7)),
            aaaa: None,
        })
        .await;

        let dual = build_upstream_resolver(
            &[(dual_addr.ip(), dual_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let v6_only = build_upstream_resolver(
            &[(v6_addr.ip(), v6_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let drop_primary = build_upstream_resolver(
            &[(drop_addr.ip(), drop_addr.port())],
            Duration::from_millis(150),
            false,
        )
        .unwrap();
        let nx_primary = build_upstream_resolver(
            &[(nx_addr.ip(), nx_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let fallback = build_upstream_resolver(
            &[(fb_addr.ip(), fb_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        // 1. Normal host without underscore is untouched and triggers zero extra queries.
        let normal = resolve_android_srv_targets(
            Some(&dual),
            &fallback,
            vec![SrvRecord {
                name: "voice.example.test".into(),
                port: 9987,
                priority: 10,
                weight: 5,
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(normal[0].name, "voice.example.test");
        assert_eq!(dual_calls.load(Ordering::SeqCst), 0);
        assert_eq!(fb_calls.load(Ordering::SeqCst), 0);

        // 2. Cloudflare-style underscore SRV target resolves IPv4-first when system DNS is not IPv6-only.
        let cf = resolve_android_srv_targets(
            Some(&dual),
            &fallback,
            vec![SrvRecord {
                name: "_dc-srv.099068f77b5f._ts3._udp.ts.example.test".into(),
                port: 9987,
                priority: 10,
                weight: 0,
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(cf[0].name, "203.0.113.42");
        assert_eq!(cf[0].port, 9987);
        assert_eq!(cf[0].priority, 10);
        assert_eq!(fb_calls.load(Ordering::SeqCst), 0);

        // 3. IPv6-only underscore SRV target resolves to IPv6 literal.
        let ipv6 = resolve_android_srv_targets(
            Some(&v6_only),
            &fallback,
            vec![SrvRecord {
                name: "_v6._ts3._udp.ts.example.test".into(),
                port: 10005,
                priority: 5,
                weight: 0,
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(ipv6[0].name, "2001:db8::99");
        assert_eq!(ipv6[0].port, 10005);

        // 4. Primary timeout retries fallback upstream.
        let retried = resolve_android_srv_targets(
            Some(&drop_primary),
            &fallback,
            vec![SrvRecord {
                name: "_dc-srv.retry._ts3._udp.ts.example.test".into(),
                port: 9987,
                priority: 10,
                weight: 0,
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(retried[0].name, "198.51.100.7");
        assert!(fb_calls.load(Ordering::SeqCst) >= 1);

        // 5. Authoritative NXDOMAIN keeps original name without touching fallback.
        let fb_before_nx = fb_calls.load(Ordering::SeqCst);
        let missing = resolve_android_srv_targets(
            Some(&nx_primary),
            &fallback,
            vec![SrvRecord {
                name: "_missing._ts3._udp.ts.example.test".into(),
                port: 9987,
                priority: 10,
                weight: 0,
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(missing[0].name, "_missing._ts3._udp.ts.example.test");
        assert_eq!(fb_calls.load(Ordering::SeqCst), fb_before_nx);

        dual_task.abort();
        v6_task.abort();
        drop_task.abort();
        nx_task.abort();
        fb_task.abort();
    }

    #[tokio::test]
    async fn android_resolver_rewrites_underscore_resolved_addrs_for_ipv4_and_ipv6() {
        let (v4_addr, _, v4_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: Some(Ipv4Addr::new(203, 0, 113, 42)),
            aaaa: None,
        })
        .await;
        let (v6_addr, _, v6_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: None,
            aaaa: Some("2001:db8::99".parse().unwrap()),
        })
        .await;
        let v4_resolver = build_upstream_resolver(
            &[(v4_addr.ip(), v4_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let v6_resolver = build_upstream_resolver(
            &[(v6_addr.ip(), v6_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        let now = Instant::now();
        let rewritten_v4 = rewrite_underscore_resolved_addrs(
            Some(&v4_resolver),
            &v4_resolver,
            vec![
                ResolvedAddr {
                    addr: "_dc-srv.abc._ts3._udp.ts.example.test:10005".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
                ResolvedAddr {
                    addr: "voice.example.test:9987".into(),
                    source: Some(ResolveSource::Direct.as_str().into()),
                    expiry: Some(now),
                },
                ResolvedAddr {
                    addr: "[2001:db8::1]:9987".into(),
                    source: Some(ResolveSource::Direct.as_str().into()),
                    expiry: Some(now),
                },
            ],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(rewritten_v4[0].addr, "203.0.113.42:10005");
        assert_eq!(rewritten_v4[1].addr, "voice.example.test:9987");
        assert_eq!(rewritten_v4[2].addr, "[2001:db8::1]:9987");

        let rewritten_v6 = rewrite_underscore_resolved_addrs(
            Some(&v6_resolver),
            &v6_resolver,
            vec![ResolvedAddr {
                addr: "_v6.example.test:10006".into(),
                source: Some(ResolveSource::TSDNSSRV.as_str().into()),
                expiry: Some(now),
            }],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(rewritten_v6[0].addr, "[2001:db8::99]:10006");

        v4_task.abort();
        v6_task.abort();
    }

    #[tokio::test]
    async fn android_resolver_short_circuits_multi_srv_and_skips_single_label_underscore() {
        let (ip_addr, ip_calls, ip_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: Some(Ipv4Addr::new(203, 0, 113, 88)),
            aaaa: None,
        })
        .await;
        let upstream = build_upstream_resolver(
            &[(ip_addr.ip(), ip_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        // Single-label underscore nickname must not trigger public DNS lookup.
        assert!(!needs_android_ip_resolution("my_clan"));
        assert!(!needs_android_ip_resolution("203.0.113.10"));
        assert!(needs_android_ip_resolution(
            "_dc-srv.abc._ts3._udp.ts.example.test"
        ));

        let nick_inner = Resolver::with_options(ResolverOptions {
            nickname_lookup: false,
            resolve_srv: Some(Arc::new(|_name, _sig| Box::pin(async { Ok(Vec::new()) }))),
            ..ResolverOptions::default()
        })
        .unwrap();
        let nick_resolver = AndroidResolver::with_upstreams(
            nick_inner,
            Some(upstream.clone()),
            upstream.clone(),
            false,
        );
        let nick_resolved = nick_resolver.resolve("my_clan:9987", None).await.unwrap();
        assert_eq!(nick_resolved[0].addr, "my_clan:9987");
        assert_eq!(ip_calls.load(Ordering::SeqCst), 0);

        // Multi-SRV: 3 underscore candidates; AndroidResolver resolves only the first usable one.
        let srv_inner = Resolver::with_options(ResolverOptions {
            nickname_lookup: false,
            resolve_srv: Some(Arc::new(|_name, _sig| {
                Box::pin(async {
                    Ok(vec![
                        SrvRecord {
                            name: "_first._ts3._udp.ts.example.test".into(),
                            port: 9987,
                            priority: 10,
                            weight: 0,
                        },
                        SrvRecord {
                            name: "_second._ts3._udp.ts.example.test".into(),
                            port: 9988,
                            priority: 20,
                            weight: 0,
                        },
                        SrvRecord {
                            name: "_third._ts3._udp.ts.example.test".into(),
                            port: 9989,
                            priority: 30,
                            weight: 0,
                        },
                    ])
                })
            })),
            ..ResolverOptions::default()
        })
        .unwrap();
        let srv_resolver =
            AndroidResolver::with_upstreams(srv_inner, Some(upstream.clone()), upstream, false);
        let resolved = srv_resolver.resolve("ts.example.test", None).await.unwrap();
        assert_eq!(resolved[0].addr, "203.0.113.88:9987");
        // Only the first target is queried (1 A + 1 AAAA = 2 queries), not all 3 targets.
        assert_eq!(ip_calls.load(Ordering::SeqCst), 2);
        // Subsequent targets remain untouched because resolution short-circuited on the first.
        assert_eq!(resolved[1].addr, "_second._ts3._udp.ts.example.test:9988");
        assert_eq!(resolved[2].addr, "_third._ts3._udp.ts.example.test:9989");

        // Multi-SRV timeout: primary & fallback both drop; stops after first candidate (1 round each, no serial timeout on remaining SRVs).
        let (drop_primary_addr, drop_primary_calls, drop_primary_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let (drop_fb_addr, drop_fb_calls, drop_fb_task) =
            spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let drop_primary = build_upstream_resolver(
            &[(drop_primary_addr.ip(), drop_primary_addr.port())],
            Duration::from_millis(120),
            false,
        )
        .unwrap();
        let drop_fb = build_upstream_resolver(
            &[(drop_fb_addr.ip(), drop_fb_addr.port())],
            Duration::from_millis(120),
            false,
        )
        .unwrap();
        let now = Instant::now();
        let timed_out = rewrite_underscore_resolved_addrs(
            Some(&drop_primary),
            &drop_fb,
            vec![
                ResolvedAddr {
                    addr: "_drop-1._ts3._udp.ts.example.test:9987".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
                ResolvedAddr {
                    addr: "_drop-2._ts3._udp.ts.example.test:9988".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
                ResolvedAddr {
                    addr: "_drop-3._ts3._udp.ts.example.test:9989".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
            ],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(timed_out[0].addr, "_drop-1._ts3._udp.ts.example.test:9987");
        // attempts=0 => exactly 1 A + 1 AAAA packet per resolver for only the first candidate.
        assert_eq!(drop_primary_calls.load(Ordering::SeqCst), 2);
        assert_eq!(drop_fb_calls.load(Ordering::SeqCst), 2);

        // First candidate NXDOMAIN promotes the next usable candidate to index 0.
        let (nx_addr, _, nx_task) = spawn_mock_srv_dns(MockDnsAnswer::NxDomain).await;
        let nx_upstream = build_upstream_resolver(
            &[(nx_addr.ip(), nx_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();
        let promoted = rewrite_underscore_resolved_addrs(
            Some(&nx_upstream),
            &nx_upstream,
            vec![
                ResolvedAddr {
                    addr: "_missing._ts3._udp.ts.example.test:9987".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
                ResolvedAddr {
                    addr: "voice.example.test:9988".into(),
                    source: Some(ResolveSource::SRV.as_str().into()),
                    expiry: Some(now),
                },
            ],
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(promoted[0].addr, "voice.example.test:9988");

        ip_task.abort();
        drop_primary_task.abort();
        drop_fb_task.abort();
        nx_task.abort();
    }

    #[tokio::test]
    async fn android_ip_lookup_falls_back_on_nodata_a_plus_timeout_aaaa_and_honors_ipv6_preference()
    {
        // Pure IPv6 system DNS prefers IPv6; empty or mixed/IPv4 system DNS prefers IPv4.
        assert!(!should_prefer_ipv6(&[]));
        assert!(!should_prefer_ipv6(&[IpAddr::V4(Ipv4Addr::new(
            223, 6, 6, 6
        ))]));
        assert!(!should_prefer_ipv6(&[
            IpAddr::V6("2400:3200::1".parse().unwrap()),
            IpAddr::V4(Ipv4Addr::new(223, 6, 6, 6)),
        ]));
        assert!(should_prefer_ipv6(&[
            IpAddr::V6("2400:3200::1".parse().unwrap()),
            IpAddr::V6("2606:4700:4700::1111".parse().unwrap()),
        ]));

        // 1. A=NODATA + AAAA=Timeout on primary must trigger fallback (not masked as NoRecords).
        let (partial_addr, _, partial_task) =
            spawn_mock_srv_dns(MockDnsAnswer::NoDataADropAaaa).await;
        let (fb_v6_addr, fb_v6_calls, fb_v6_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: None,
            aaaa: Some("2001:db8::cafe".parse().unwrap()),
        })
        .await;
        let primary_partial = build_upstream_resolver(
            &[(partial_addr.ip(), partial_addr.port())],
            Duration::from_millis(150),
            false,
        )
        .unwrap();
        let fallback_v6 = build_upstream_resolver(
            &[(fb_v6_addr.ip(), fb_v6_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        let ips = query_ip_with_fallback(
            Some(&primary_partial),
            &fallback_v6,
            "_v6only._ts3._udp.ts.example.test",
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(ips, vec![IpAddr::V6("2001:db8::cafe".parse().unwrap())]);
        assert!(fb_v6_calls.load(Ordering::SeqCst) >= 1);

        // 2. Dual-stack underscore host orders IPv6 first when prefer_ipv6=true, IPv4 first when false.
        let (dual_addr, _, dual_task) = spawn_mock_srv_dns(MockDnsAnswer::HostIps {
            a: Some(Ipv4Addr::new(203, 0, 113, 55)),
            aaaa: Some("2001:db8::55".parse().unwrap()),
        })
        .await;
        let dual_resolver = build_upstream_resolver(
            &[(dual_addr.ip(), dual_addr.port())],
            Duration::from_millis(500),
            false,
        )
        .unwrap();

        let v6_first = query_ip_with_fallback(
            Some(&dual_resolver),
            &fallback_v6,
            "_dual-v6._ts3._udp.ts.example.test",
            true,
            None,
        )
        .await
        .unwrap();
        assert_eq!(
            v6_first,
            vec![
                IpAddr::V6("2001:db8::55".parse().unwrap()),
                IpAddr::V4(Ipv4Addr::new(203, 0, 113, 55)),
            ]
        );

        let v4_first = query_ip_with_fallback(
            Some(&dual_resolver),
            &fallback_v6,
            "_dual-v4._ts3._udp.ts.example.test",
            false,
            None,
        )
        .await
        .unwrap();
        assert_eq!(
            v4_first,
            vec![
                IpAddr::V4(Ipv4Addr::new(203, 0, 113, 55)),
                IpAddr::V6("2001:db8::55".parse().unwrap()),
            ]
        );

        partial_task.abort();
        fb_v6_task.abort();
        dual_task.abort();
    }

    #[tokio::test]
    async fn android_resolver_propagates_abort_signal_promptly() {
        let (drop_addr, _, drop_task) = spawn_mock_srv_dns(MockDnsAnswer::Drop).await;
        let slow_upstream = build_upstream_resolver(
            &[(drop_addr.ip(), drop_addr.port())],
            Duration::from_secs(5),
            false,
        )
        .unwrap();

        // 1. Pre-aborted signal returns immediately without waiting for DNS timeout.
        let pre_aborted = AbortSignal::new();
        pre_aborted.abort_with_reason("cancelled-before-query");
        let err = query_ip_with_fallback(
            Some(&slow_upstream),
            &slow_upstream,
            "_abort-pre._ts3._udp.ts.example.test",
            false,
            Some(&pre_aborted),
        )
        .await
        .unwrap_err();
        assert!(matches!(err, DnsFallbackError::Aborted(ref r) if r == "cancelled-before-query"));

        // 2. In-flight abort interrupts AndroidResolver::resolve well before the 5s DNS timeout.
        let inner = Resolver::with_options(ResolverOptions {
            nickname_lookup: false,
            resolve_srv: Some(Arc::new(|_name, _sig| {
                Box::pin(async {
                    Ok(vec![SrvRecord {
                        name: "_abort-mid._ts3._udp.ts.example.test".into(),
                        port: 9987,
                        priority: 10,
                        weight: 0,
                    }])
                })
            })),
            ..ResolverOptions::default()
        })
        .unwrap();
        let android_resolver = AndroidResolver::with_upstreams(
            inner,
            Some(slow_upstream.clone()),
            slow_upstream,
            false,
        );

        let mid_abort = AbortSignal::new();
        let trigger = mid_abort.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(60)).await;
            trigger.abort_with_reason("cancelled-in-flight");
        });

        let started = Instant::now();
        let err = android_resolver
            .resolve("ts.example.test", Some(&mid_abort))
            .await
            .unwrap_err();
        assert!(started.elapsed() < Duration::from_secs(2));
        assert!(err.to_string().contains("cancelled-in-flight"));

        drop_task.abort();
    }
}
