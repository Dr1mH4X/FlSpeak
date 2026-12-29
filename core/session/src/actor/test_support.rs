use super::*;

pub(super) fn audio_actor() -> Actor {
    let (events, _) = broadcast::channel(16);
    let (commands, _) = mpsc::unbounded_channel();
    let (_, audio) = mpsc::channel(16);
    let voice = VoiceEngine::spawn(|_| {}, |_| {}).unwrap();
    let (levels, _, _) = crate::events::level_channel();
    let mut actor = Actor::new(
        PathBuf::new(),
        ServerRegistry::new(),
        events,
        commands,
        SessionAudio {
            voice,
            events: audio,
            levels,
            enabled: false,
        },
    );
    actor.state = SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: true,
    };
    actor.active_connection_identity_id = Some("default".into());
    actor.self_channel_id = 5;
    actor.capture_active = true;
    actor.sync_voice_gate();
    actor
}

pub(super) fn client_info(id: i32, channel_id: u64, nickname: &str) -> ClientInfo {
    ClientInfo {
        id,
        nickname: nickname.to_string(),
        channel_id,
        ..ClientInfo::default()
    }
}
