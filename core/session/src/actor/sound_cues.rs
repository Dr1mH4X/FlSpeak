//! Actor-side member local audio override resolution and local sound cue orchestration.

use audio::cues::SoundCueKind;
use audio::member_audio::MemberAudioParams;

use crate::sound_cues;
use crate::{
    AudioSettings, ClientView, SessionError, SessionEvent, SettingsManager, SoundCuesSettings,
};

use super::*;

impl Actor {
    /// Resolves persisted UID-keyed local volume/mute overrides onto every active remote
    /// `client_id` (covering reconnects and multi-client sessions sharing a UID).
    pub(in crate::actor) fn sync_member_audio_overrides(&mut self) {
        let mut next: Vec<(i32, MemberAudioParams)> = if !self.member_audio.is_empty() {
            let (_, clients) = self.directory.snapshot_slices();
            clients
                .iter()
                .filter(|client| Some(client.id) != self.self_client_id && !client.uid.is_empty())
                .filter_map(|client| {
                    let params =
                        AudioSettings::lookup_member_audio(&self.member_audio, &client.uid);
                    (!params.is_default()).then_some((client.id, params))
                })
                .collect()
        } else {
            Vec::new()
        };
        next.sort_by_key(|(client_id, _)| *client_id);
        if next != self.last_member_audio_map {
            self.last_member_audio_map = next.clone();
            let _ = self.voice.set_member_audio(next);
        }
    }

    pub(in crate::actor) fn set_member_audio(
        &mut self,
        uid: String,
        volume_offset_percent: i32,
        muted: bool,
        persist: bool,
    ) -> Result<(), SessionError> {
        let trimmed = uid.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        let prev = self.member_audio.clone();
        let prev_dirty = self.member_audio_dirty;

        AudioSettings::upsert_member_audio(
            &mut self.member_audio,
            trimmed,
            volume_offset_percent,
            muted,
        );
        if persist {
            if !self.store_path.as_os_str().is_empty()
                && let Err(err) = SettingsManager::update_member_audio(self.member_audio.clone())
                    .map_err(SessionError::Storage)
            {
                self.member_audio = prev;
                self.member_audio_dirty = prev_dirty;
                return Err(err);
            }
            self.member_audio_dirty = false;
        } else {
            self.member_audio_dirty = true;
        }

        self.sync_member_audio_overrides();
        if self.member_audio != prev || persist {
            self.emit(SessionEvent::MemberAudioChanged(self.member_audio.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn schedule_load_custom_sound_cues(&self) {
        if self.store_path.as_os_str().is_empty() || self.sound_cues.custom_files.is_empty() {
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let store_path = self.store_path.clone();
        let custom_files = self.sound_cues.custom_files.clone();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let loaded = sound_cues::load_custom_cues_blocking(&store_path, &custom_files);
            let _ = signals.send(SessionSignal::CustomSoundCuesLoaded(loaded));
        });
    }

    pub(in crate::actor) fn spawn_register_builtin_sound_cues(
        &self,
        assets: Vec<(String, Vec<u8>)>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            let _ = reply.send(Err(SessionError::Closed));
            return;
        };
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let decoded = sound_cues::decode_builtin_cues_blocking(assets);
            let _ = signals.send(SessionSignal::BuiltinSoundCuesLoaded { decoded, reply });
        });
    }

    pub(in crate::actor) fn handle_builtin_sound_cues_loaded(
        &mut self,
        decoded: Vec<(SoundCueKind, Arc<[f32]>)>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        for (kind, samples) in decoded {
            self.sound_cue_store.set_builtin(kind, samples);
        }
        let _ = reply.send(Ok(()));
    }

    pub(in crate::actor) fn handle_custom_sound_cues_loaded(
        &mut self,
        loaded: Vec<(SoundCueKind, Arc<[f32]>)>,
    ) {
        for (kind, samples) in loaded {
            self.sound_cue_store.set_custom(kind, samples);
        }
    }

    pub(in crate::actor) fn set_sound_cues_config(
        &mut self,
        mut config: SoundCuesSettings,
        persist: bool,
    ) -> Result<(), SessionError> {
        let prev = self.sound_cues.clone();
        let prev_dirty = self.sound_cues_dirty;

        config.volume_percent = config.volume_percent.min(100);
        // Custom file mappings are mutated exclusively by set/clear_custom_sound_cue.
        config.custom_files = self.sound_cues.custom_files.clone();
        self.sound_cues = config;

        if persist {
            if !self.store_path.as_os_str().is_empty()
                && let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                    .map_err(SessionError::Storage)
            {
                self.sound_cues = prev;
                self.sound_cues_dirty = prev_dirty;
                return Err(err);
            }
            self.sound_cues_dirty = false;
        } else {
            self.sound_cues_dirty = true;
        }

        if self.sound_cues != prev || persist {
            self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn spawn_set_custom_sound_cue(
        &self,
        cue_id: String,
        source_path: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            let _ = reply.send(Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            )));
            return;
        };
        if self.store_path.as_os_str().is_empty() {
            let _ = reply.send(Err(SessionError::Storage(
                "settings store path is unavailable".into(),
            )));
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            let _ = reply.send(Err(SessionError::Closed));
            return;
        };
        let store_path = self.store_path.clone();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let result = sound_cues::import_custom_cue_blocking(
                &store_path,
                kind,
                std::path::Path::new(&source_path),
            );
            let _ = signals.send(SessionSignal::CustomSoundCueImported {
                cue_id,
                result,
                reply,
            });
        });
    }

    pub(in crate::actor) fn handle_custom_sound_cue_imported(
        &mut self,
        cue_id: String,
        result: Result<(String, Arc<[f32]>), SessionError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let outcome = match result {
            Ok((filename, samples)) => {
                let Some(kind) = SoundCueKind::from_id(&cue_id) else {
                    let _ = reply.send(Err(SessionError::SoundCueUnsupportedFormat(
                        "unknown sound cue id".into(),
                    )));
                    return;
                };
                let prev = self.sound_cues.clone();
                self.sound_cues.custom_files.insert(cue_id, filename);
                if !self.store_path.as_os_str().is_empty()
                    && let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                        .map_err(SessionError::Storage)
                {
                    self.sound_cues = prev;
                    let _ = reply.send(Err(err));
                    return;
                }
                self.sound_cue_store.set_custom(kind, samples);
                self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
                Ok(())
            }
            Err(err) => Err(err),
        };
        let _ = reply.send(outcome);
    }

    pub(in crate::actor) fn clear_custom_sound_cue(
        &mut self,
        cue_id: String,
    ) -> Result<(), SessionError> {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            return Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            ));
        };
        let removed = self.sound_cues.custom_files.remove(&cue_id);
        if let Some(ref filename) = removed {
            if !self.store_path.as_os_str().is_empty() {
                if let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                    .map_err(SessionError::Storage)
                {
                    self.sound_cues
                        .custom_files
                        .insert(cue_id, filename.clone());
                    return Err(err);
                }
                if let Err(err) = sound_cues::remove_custom_cue_file(&self.store_path, filename) {
                    tracing::warn!(
                        target: "session",
                        cue_id = %cue_id,
                        error = %err,
                        "failed to remove cleared custom sound cue file"
                    );
                }
            }
            self.sound_cue_store.remove_custom(kind);
            self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn preview_sound_cue(
        &mut self,
        cue_id: String,
    ) -> Result<(), SessionError> {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            return Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            ));
        };
        self.play_cue(kind, true, true);
        Ok(())
    }

    pub(in crate::actor) fn play_cue(
        &mut self,
        kind: SoundCueKind,
        bypass_deafen: bool,
        ignore_enabled: bool,
    ) {
        if !ignore_enabled
            && (!self.sound_cues.enabled || !self.sound_cues.events.is_enabled(kind.group()))
        {
            return;
        }
        let gain = (self.sound_cues.volume_percent.min(100) as f32) / 100.0;
        if gain <= 0.0 {
            return;
        }
        #[cfg(test)]
        self.played_cues.push((kind, bypass_deafen));
        if self.audio_enabled
            && let Some(samples) = self.sound_cue_store.resolve(kind)
        {
            let _ = self
                .voice
                .play_cue(kind.group(), samples, gain, bypass_deafen);
        }
    }

    /// Updates the peer roster for the current channel from a snapshot.
    /// Absorbs the initial post-connect roster and post-self-move roster silently to avoid cue floods.
    pub(in crate::actor) fn sync_channel_peers_from_snapshot(&mut self, clients: &[ClientView]) {
        if self.self_channel_id == 0 {
            self.channel_peers_snapshot.clear();
            self.channel_roster_channel_id = 0;
            return;
        }
        let next_peers: std::collections::HashSet<i32> = clients
            .iter()
            .filter(|client| {
                client.channel_id == self.self_channel_id && Some(client.id) != self.self_client_id
            })
            .map(|client| client.id)
            .collect();
        if self.channel_roster_channel_id != self.self_channel_id {
            self.channel_peers_snapshot = next_peers;
            self.channel_roster_channel_id = self.self_channel_id;
            return;
        }
        let joined = next_peers
            .difference(&self.channel_peers_snapshot)
            .next()
            .is_some();
        let left = self
            .channel_peers_snapshot
            .difference(&next_peers)
            .next()
            .is_some();
        self.channel_peers_snapshot = next_peers;
        if joined {
            self.play_cue(SoundCueKind::ChannelJoin, false, false);
        } else if left {
            self.play_cue(SoundCueKind::ChannelLeave, false, false);
        }
    }

    pub(in crate::actor) fn rebuild_channel_peers_silently(&mut self, channel_id: u64) {
        self.channel_peers_snapshot.clear();
        if channel_id == 0 || !self.directory.subscribed_all_channels() {
            // Defer roster lock-in until the follow-up snapshot finishes loading occupants.
            self.channel_roster_channel_id = 0;
            return;
        }
        let (_, clients) = self.directory.snapshot_slices();
        for client in clients {
            if client.channel_id == channel_id && Some(client.id) != self.self_client_id {
                self.channel_peers_snapshot.insert(client.id);
            }
        }
        self.channel_roster_channel_id = channel_id;
    }

    pub(in crate::actor) fn on_peer_joined_channel(&mut self, client_id: i32, channel_id: u64) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
            || channel_id != self.self_channel_id
        {
            return;
        }
        if self.channel_peers_snapshot.insert(client_id) {
            self.play_cue(SoundCueKind::ChannelJoin, false, false);
        }
    }

    pub(in crate::actor) fn on_peer_moved_channel(&mut self, client_id: i32, channel_id: u64) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
        {
            return;
        }
        if channel_id == self.self_channel_id {
            if self.channel_peers_snapshot.insert(client_id) {
                self.play_cue(SoundCueKind::ChannelJoin, false, false);
            }
        } else if self.channel_peers_snapshot.remove(&client_id) {
            self.play_cue(SoundCueKind::ChannelLeave, false, false);
        }
    }

    pub(in crate::actor) fn on_peer_left_channel(&mut self, client_id: i32) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
        {
            return;
        }
        if self.channel_peers_snapshot.remove(&client_id) {
            self.play_cue(SoundCueKind::ChannelLeave, false, false);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::audio_actor;
    use crate::{ChannelView, SoundCueEventToggles};

    fn peer_row(id: i32, uid: &str, channel_id: u64) -> ClientView {
        ClientView {
            id,
            uid: uid.into(),
            nickname: format!("peer-{id}"),
            channel_id,
            ..ClientView::default()
        }
    }

    #[tokio::test]
    async fn member_audio_syncs_across_reconnect_client_id_and_multi_client_same_uid() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor
            .set_member_audio("alice-uid".into(), 40, false, false)
            .unwrap();

        let ch = vec![ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        }];
        // Two active clients share alice-uid; both receive the override.
        actor.commit_snapshot(
            ch.clone(),
            vec![
                peer_row(1, "self-uid", 5),
                peer_row(7, "alice-uid", 5),
                peer_row(19, "alice-uid", 5),
                peer_row(8, "bob-uid", 5),
            ],
            true,
        );
        assert_eq!(actor.last_member_audio_map.len(), 2);
        assert_eq!(actor.last_member_audio_map[0].0, 7);
        assert_eq!(actor.last_member_audio_map[0].1.volume_offset_percent, 40);
        assert_eq!(actor.last_member_audio_map[1].0, 19);
        assert_eq!(actor.last_member_audio_map[1].1.volume_offset_percent, 40);

        // Alice reconnects with a new client_id (42) replacing 7.
        actor
            .handle_signal(SessionSignal::ClientLeft { epoch: 0, id: 7 })
            .await;
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(42, "alice-uid", 5),
                avatar_hash: None,
            })
            .await;
        assert_eq!(actor.last_member_audio_map.len(), 2);
        assert_eq!(actor.last_member_audio_map[0].0, 19);
        assert_eq!(actor.last_member_audio_map[1].0, 42);

        // Resetting back to default evicts both client overrides.
        actor
            .set_member_audio("alice-uid".into(), 0, false, false)
            .unwrap();
        assert!(actor.last_member_audio_map.is_empty());
    }

    #[tokio::test]
    async fn cue_triggers_suppress_initial_and_self_move_flood_and_cover_events() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;

        let ch5 = ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        };
        let ch9 = ChannelView {
            id: 9,
            name: "Side".into(),
            ..ch5.clone()
        };

        // 1. Initial connect snapshot emits NO channel_join flood.
        actor.commit_snapshot(
            vec![ch5.clone(), ch9.clone()],
            vec![
                peer_row(1, "self-uid", 5),
                peer_row(2, "u2", 5),
                peer_row(3, "u3", 5),
                peer_row(4, "u4", 9),
            ],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // 2. Peer joining or moving into another channel plays no cue.
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(10, "u10", 9),
                avatar_hash: None,
            })
            .await;
        assert!(actor.played_cues.is_empty());

        // 3. Peer entering / leaving current channel plays exact cues.
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(11, "u11", 5),
                avatar_hash: None,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 11,
                channel_id: 9,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 4,
                channel_id: 5,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientLeft { epoch: 0, id: 4 })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::ChannelJoin, false),
                (SoundCueKind::ChannelLeave, false),
                (SoundCueKind::ChannelJoin, false),
                (SoundCueKind::ChannelLeave, false),
            ]
        );
        actor.played_cues.clear();

        // 4. Self move absorbs target channel occupants silently (no flood).
        actor.self_channel_id = 9;
        actor.rebuild_channel_peers_silently(9);
        actor.commit_snapshot(
            vec![ch5, ch9],
            vec![
                peer_row(1, "self-uid", 9),
                peer_row(10, "u10", 9),
                peer_row(11, "u11", 9),
            ],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // 5. Poke & remote DM trigger cues; self DM echo & channel message do not.
        actor
            .handle_signal(SessionSignal::Poked {
                epoch: 0,
                from: "Alice".into(),
                message: "hey".into(),
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Alice".into(),
                    from_uid: "alice".into(),
                    from_id: 2,
                    message: "hi".into(),
                    target_mode: 1,
                    target_id: 1,
                    peer_uid: "alice".into(),
                    from_self: false,
                    at: 1,
                },
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Self".into(),
                    from_uid: "self-uid".into(),
                    from_id: 1,
                    message: "echo".into(),
                    target_mode: 1,
                    target_id: 2,
                    peer_uid: "alice".into(),
                    from_self: true,
                    at: 2,
                },
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Alice".into(),
                    from_uid: "alice".into(),
                    from_id: 2,
                    message: "channel msg".into(),
                    target_mode: 2,
                    target_id: 9,
                    peer_uid: String::new(),
                    from_self: false,
                    at: 3,
                },
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::Poke, false),
                (SoundCueKind::DmReceive, false),
            ]
        );
        actor.played_cues.clear();

        // 6. Mic / speaker toggles emit only on change; speaker_mute sets bypass_deafen=true.
        actor.apply_muted(true).unwrap();
        actor.apply_muted(true).unwrap();
        actor.apply_muted(false).unwrap();
        actor.apply_deafened(true).unwrap();
        actor.apply_deafened(true).unwrap();
        actor.apply_deafened(false).unwrap();
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::MicMute, false),
                (SoundCueKind::MicUnmute, false),
                (SoundCueKind::SpeakerMute, true),
                (SoundCueKind::SpeakerUnmute, false),
            ]
        );
        actor.played_cues.clear();

        // 7. Disabled master / group toggle suppresses normal cues while preview bypasses both.
        actor
            .set_sound_cues_config(
                SoundCuesSettings {
                    enabled: false,
                    volume_percent: 60,
                    events: SoundCueEventToggles {
                        poke: false,
                        ..Default::default()
                    },
                    custom_files: Default::default(),
                },
                false,
            )
            .unwrap();
        actor
            .handle_signal(SessionSignal::Poked {
                epoch: 0,
                from: "Bob".into(),
                message: "muted".into(),
            })
            .await;
        assert!(actor.played_cues.is_empty());
        actor.preview_sound_cue("poke".into()).unwrap();
        assert_eq!(actor.played_cues, vec![(SoundCueKind::Poke, true)]);

        // 8. Disconnected call / connection loss without active client does not emit Disconnect.
        actor.played_cues.clear();
        actor
            .set_sound_cues_config(SoundCuesSettings::default(), false)
            .unwrap();
        actor.disconnect().await.unwrap();
        actor.on_connection_lost("lost", "err".into(), true).await;
        assert!(actor.played_cues.is_empty());

        // 9. Active connection fires Disconnect once on loss/removal, and headless toggles reuse cues.
        let fake_client = Arc::new(tsclient_rs::Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            tsclient_rs::ClientOptions::default(),
        ));
        actor.client = Some(fake_client);
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 9,
        };
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
            .await;
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleSpeaker)
            .await;
        actor.on_connection_lost("lost", "err".into(), false).await;
        actor.on_connection_lost("lost", "err".into(), false).await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::MicMute, false),
                (SoundCueKind::SpeakerMute, true),
                (SoundCueKind::Disconnect, false),
            ]
        );
    }
}
