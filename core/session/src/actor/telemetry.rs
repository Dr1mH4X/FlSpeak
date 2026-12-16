use super::*;

const NETWORK_SAMPLE_ERROR_LOG_INTERVAL: Duration = Duration::from_secs(30);
pub(super) const FEC_TELEMETRY_INTERVAL: Duration = Duration::from_secs(6);
const FEC_TELEMETRY_REUSE_WINDOW: Duration = Duration::from_secs(5);

impl Actor {
    pub(super) fn record_network_probe(&mut self, started: Instant, reached: bool) {
        let round_trip = self.client.as_ref().and_then(|client| client.round_trip());
        let packet_loss = self.client.as_ref().and_then(|client| client.packet_loss());
        if let Some(monitor) = &mut self.network_monitor {
            monitor.apply_round_trip(round_trip);
            monitor.apply_packet_loss(packet_loss);
            let round_trip_ms = reached.then(|| started.elapsed().as_secs_f64() * 1_000.0);
            let telemetry = monitor.record(round_trip_ms, now_millis());
            self.emit_ui_network(telemetry);
        }
        self.update_adaptive_fec();
    }

    /// 遥测面板打开时按需查询自身连接统计。命令写入仍在 actor 内串行执行，
    /// 只等 `send_command_no_wait` 完成，不等待服务器回包；回包通过
    /// `notifyconnectioninfo` 回到信号队列。
    pub(super) async fn sample_network(&mut self) -> Result<(), SessionError> {
        let client = self.connected()?;
        let client_id = self.self_client_id.ok_or(SessionError::NotConnected)?;
        self.last_connection_info_query = Some(Instant::now());
        let result = client
            .send_command_no_wait(&format!("getconnectioninfo clid={client_id}"))
            .await
            .map_err(protocol_error);
        match &result {
            Ok(()) => {
                self.last_network_sample_error = None;
                self.connection_info_denied = false;
            }
            Err(error) => {
                let now = Instant::now();
                let should_log = self.last_network_sample_error.is_none_or(|last| {
                    now.duration_since(last) >= NETWORK_SAMPLE_ERROR_LOG_INTERVAL
                });
                if should_log {
                    self.last_network_sample_error = Some(now);
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("network telemetry query failed: {error}"),
                    });
                }
            }
        }
        result
    }

    /// 仅在已连接且处于 Opus Voice 活跃语音采集/发送状态时低频自驱动遥测，
    /// 复用遥测面板 1 Hz 采样不重复发包，服务端拒绝时静默熔断回退本地丢包估算。
    pub(super) async fn handle_fec_telemetry_tick(&mut self) {
        if self.current_codec != VOICE_CODEC || !self.capture_active || !self.voice_gate_open() {
            return;
        }
        let Some(client) = self.client.clone() else {
            return;
        };
        let Some(client_id) = self.self_client_id else {
            return;
        };
        let packet_loss = client.packet_loss();
        if let Some(monitor) = &mut self.network_monitor {
            monitor.apply_packet_loss(packet_loss);
        }

        let recently_queried = self
            .last_connection_info_query
            .is_some_and(|last| last.elapsed() < FEC_TELEMETRY_REUSE_WINDOW);
        if !self.connection_info_denied && !recently_queried {
            self.last_connection_info_query = Some(Instant::now());
            if let Err(err) = client
                .send_command_no_wait(&format!("getconnectioninfo clid={client_id}"))
                .await
                && matches!(err, tsclient_rs::Error::ServerError { ref id, .. } if id == "2568")
            {
                // 熔断后不再轮询，只在首次触发时记一次。
                if !self.connection_info_denied {
                    tracing::info!(
                        target: "session",
                        code = "2568",
                        "server denied getconnectioninfo; stopped polling connection info and falling back to local loss estimate"
                    );
                }
                self.connection_info_denied = true;
            }
        }
        self.update_adaptive_fec();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    struct RefusedDirectory {
        calls: Arc<std::sync::Mutex<Vec<String>>>,
    }

    impl tsclient_rs::CommandMiddleware for RefusedDirectory {
        fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
            let calls = Arc::clone(&self.calls);
            Arc::new(move |command| {
                calls.lock().unwrap().push(command);
                Box::pin(async {
                    Err(tsclient_rs::Error::ServerError {
                        id: "2568".into(),
                        server_message: "insufficient client permissions".into(),
                        extra_message: None,
                    })
                })
            })
        }
    }

    #[tokio::test]
    async fn telemetry_only_samples_existing_directory_requests() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(RefusedDirectory {
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                actor.state = SessionState::Connected {
                    client_id: 1,
                    channel_id: 1,
                };
                actor.network_monitor = Some(crate::network::NetworkMonitor::new());
                let mut events = actor.events.subscribe();
                let (commands, receiver) = mpsc::unbounded_channel();
                let task = tokio::task::spawn_local(async move {
                    actor.run(receiver).await;
                });
                tokio::time::sleep(Duration::from_millis(5_100)).await;
                let idle_calls = calls.lock().unwrap().clone();
                let (reply, result) = oneshot::channel();
                commands
                    .send(SessionCommand::ListChannels { reply })
                    .unwrap();
                assert!(result.await.unwrap().is_err());
                let telemetry = loop {
                    if let SessionEvent::Network(telemetry) = events.recv().await.unwrap() {
                        break telemetry;
                    }
                };
                let directory_calls = calls.lock().unwrap().clone();
                commands.send(SessionCommand::Shutdown).unwrap();
                task.await.unwrap();
                assert!(idle_calls.is_empty());
                assert_eq!(directory_calls.len(), 1);
                assert!(directory_calls[0].starts_with("channellist "));
                assert_eq!(telemetry.probes_sent, 1);
                assert_eq!(telemetry.probes_failed, 0);
                assert!(telemetry.round_trip_ms.is_some());
            })
            .await;
    }

    #[tokio::test]
    async fn network_sampling_sends_through_the_actor_queue() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(RefusedDirectory {
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                actor.self_client_id = Some(7);
                let (commands, receiver) = mpsc::unbounded_channel();
                let task = tokio::task::spawn_local(async move {
                    actor.run(receiver).await;
                });

                let (reply, result) = oneshot::channel();
                commands
                    .send(SessionCommand::SampleNetwork { reply })
                    .unwrap();
                assert!(result.await.unwrap().is_err());
                assert_eq!(
                    calls.lock().unwrap().last().map(String::as_str),
                    Some("getconnectioninfo clid=7")
                );

                commands.send(SessionCommand::Shutdown).unwrap();
                task.await.unwrap();
            })
            .await;
    }

    #[tokio::test]
    async fn fec_telemetry_tick_dedups_panel_queries_and_circuit_breaks_on_2568() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(RefusedDirectory {
                            calls: Arc::clone(&calls),
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                actor.self_client_id = Some(9);
                actor.network_monitor = Some(crate::network::NetworkMonitor::new());
                actor.current_codec = VOICE_CODEC;
                actor.capture_active = true;
                actor.voice_state.muted = true;
                actor.sync_voice_gate();

                // 静音态不触发后台 FEC 轮询。
                actor.handle_fec_telemetry_tick().await;
                assert!(calls.lock().unwrap().is_empty());

                // 解静音且刚由遥测面板采样过（5s 窗口内）→ 复用面板采样，不重复发包。
                actor.voice_state.muted = false;
                actor.sync_voice_gate();
                actor.last_connection_info_query = Some(Instant::now());
                actor.handle_fec_telemetry_tick().await;
                assert!(calls.lock().unwrap().is_empty());

                // 超过复用窗口后发一次 getconnectioninfo，遇 2568 立即熔断。
                actor.last_connection_info_query = Some(Instant::now() - Duration::from_secs(10));
                actor.handle_fec_telemetry_tick().await;
                assert_eq!(calls.lock().unwrap().len(), 1);
                assert_eq!(calls.lock().unwrap()[0], "getconnectioninfo clid=9");
                assert!(actor.connection_info_denied);

                // 熔断后再次 tick 不再发包，回退本地估算。
                actor.last_connection_info_query = Some(Instant::now() - Duration::from_secs(10));
                actor.handle_fec_telemetry_tick().await;
                assert_eq!(calls.lock().unwrap().len(), 1);
            })
            .await;
    }
}
