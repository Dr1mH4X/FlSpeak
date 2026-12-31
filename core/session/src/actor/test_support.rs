//! Test-only in-memory TeamSpeak handshake harness using `tsclient_rs::SocketFactory`.
//!
//! Completes a real encrypted `clientinitiv` + `initserver` handshake so unit tests
//! receive a genuinely `ClientStatus::Connected` `tsclient_rs::Client` without
//! touching the network or modifying upstream `tsclient-rs`.

use super::*;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};

use aes::Aes128;
use base64::Engine as _;
use cipher::{BlockEncrypt, KeyInit, KeyIvInit, StreamCipher};
use ctr::Ctr128BE;
use p256::SecretKey;
use parking_lot::Mutex;
use sha1::Sha1;
use sha2::{Digest, Sha256};
use tokio::sync::{Mutex as AsyncMutex, mpsc};
use tsclient_rs::{ClientOptions, DatagramSocket, Identity, SocketFactory};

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

const BLOCK_SIZE: usize = 16;
const TAG_SIZE: usize = 8;
const DUMMY_KEY: [u8; BLOCK_SIZE] = *b"c:\\windows\\syste";
const DUMMY_NONCE: [u8; BLOCK_SIZE] = *b"m\\firewall32.cpl";
const ALPHA: [u8; 10] = [0x11; 10];
const BETA: [u8; 10] = [0x22; 10];
const RB: [u8; BLOCK_SIZE] = {
    let mut r = [0u8; BLOCK_SIZE];
    r[BLOCK_SIZE - 1] = 0x87;
    r
};

fn xor_block(a: &[u8; BLOCK_SIZE], b: &[u8; BLOCK_SIZE]) -> [u8; BLOCK_SIZE] {
    let mut out = [0u8; BLOCK_SIZE];
    for i in 0..BLOCK_SIZE {
        out[i] = a[i] ^ b[i];
    }
    out
}

fn shift_left_1(b: &[u8; BLOCK_SIZE]) -> [u8; BLOCK_SIZE] {
    let mut out = [0u8; BLOCK_SIZE];
    let mut carry = 0u8;
    for i in (0..BLOCK_SIZE).rev() {
        let shifted = (b[i] << 1) | carry;
        carry = b[i] >> 7;
        out[i] = shifted;
    }
    out
}

fn aes_cmac_block(key: &[u8; BLOCK_SIZE], message: &[u8]) -> [u8; BLOCK_SIZE] {
    let cipher = Aes128::new(key.into());
    let mut l = [0u8; BLOCK_SIZE];
    cipher.encrypt_block((&mut l).into());
    let mut k1 = shift_left_1(&l);
    if l[0] & 0x80 != 0 {
        k1 = xor_block(&k1, &RB);
    }
    let mut k2 = shift_left_1(&k1);
    if k1[0] & 0x80 != 0 {
        k2 = xor_block(&k2, &RB);
    }

    let n = std::cmp::max(1, message.len().div_ceil(BLOCK_SIZE));
    let complete = !message.is_empty() && message.len().is_multiple_of(BLOCK_SIZE);
    let mut x = [0u8; BLOCK_SIZE];
    for block in message
        .as_chunks::<BLOCK_SIZE>()
        .0
        .iter()
        .take(n.saturating_sub(1))
    {
        x = xor_block(&x, block);
        cipher.encrypt_block((&mut x).into());
    }
    let mut last = [0u8; BLOCK_SIZE];
    let tail = &message[(n - 1) * BLOCK_SIZE..];
    last[..tail.len()].copy_from_slice(tail);
    let mn = if complete {
        xor_block(&last, &k1)
    } else {
        if tail.len() < BLOCK_SIZE {
            last[tail.len()] = 0x80;
        }
        xor_block(&last, &k2)
    };
    x = xor_block(&x, &mn);
    cipher.encrypt_block((&mut x).into());
    x
}

fn cmac_with_tag(key: &[u8; BLOCK_SIZE], tag_byte: u8, data: &[u8]) -> [u8; BLOCK_SIZE] {
    let mut input = vec![0u8; BLOCK_SIZE + data.len()];
    input[BLOCK_SIZE - 1] = tag_byte;
    input[BLOCK_SIZE..].copy_from_slice(data);
    aes_cmac_block(key, &input)
}

fn eax_encrypt(
    key: &[u8; BLOCK_SIZE],
    nonce: &[u8],
    header: &[u8],
    plaintext: &[u8],
) -> (Vec<u8>, [u8; TAG_SIZE]) {
    let n_star = cmac_with_tag(key, 0, nonce);
    let h_star = cmac_with_tag(key, 1, header);
    let mut cipher = Ctr128BE::<Aes128>::new(key.into(), (&n_star).into());
    let mut ciphertext = plaintext.to_vec();
    cipher.apply_keystream(&mut ciphertext);
    let c_star = cmac_with_tag(key, 2, &ciphertext);
    let mut tag = [0u8; TAG_SIZE];
    for i in 0..TAG_SIZE {
        tag[i] = n_star[i] ^ h_star[i] ^ c_star[i];
    }
    (ciphertext, tag)
}

fn derive_iv_struct(identity: &Identity) -> Vec<u8> {
    let exported = identity.export();
    let (d_b64, _) = exported
        .rsplit_once(':')
        .expect("exported identity contains ':'");
    let d_bytes = base64::engine::general_purpose::STANDARD
        .decode(d_b64)
        .expect("canonical base64 scalar");
    let mut padded = [0u8; 32];
    padded[32 - d_bytes.len()..].copy_from_slice(&d_bytes);
    let secret = SecretKey::from_slice(&padded).expect("valid P-256 scalar");
    let pub_key = secret.public_key();
    let shared = p256::ecdh::diffie_hellman(secret.to_nonzero_scalar(), pub_key.as_affine());
    let sha1 = Sha1::digest(shared.raw_secret_bytes());
    let mut iv_struct = Vec::with_capacity(20);
    for i in 0..10 {
        iv_struct.push(sha1[i] ^ ALPHA[i]);
    }
    for i in 0..10 {
        iv_struct.push(sha1[10 + i] ^ BETA[i]);
    }
    iv_struct
}

fn build_s2c_packet(
    key: &[u8; BLOCK_SIZE],
    nonce: &[u8],
    packet_id: u16,
    type_flagged: u8,
    plaintext: &[u8],
) -> Vec<u8> {
    let header = [
        (packet_id >> 8) as u8,
        (packet_id & 0xff) as u8,
        type_flagged,
    ];
    let (ct, tag) = eax_encrypt(key, nonce, &header, plaintext);
    let mut out = Vec::with_capacity(TAG_SIZE + header.len() + ct.len());
    out.extend_from_slice(&tag);
    out.extend_from_slice(&header);
    out.extend_from_slice(&ct);
    out
}

fn build_handshake_packets(identity: &Identity, nickname: &str) -> (Vec<u8>, Vec<u8>) {
    let alpha_b64 = base64::engine::general_purpose::STANDARD.encode(ALPHA);
    let beta_b64 = base64::engine::general_purpose::STANDARD.encode(BETA);
    let omega = identity.public_key();
    let init_iv_text = format!("clientinitiv alpha={alpha_b64} beta={beta_b64} omega={omega}");
    let init_iv_pkt = build_s2c_packet(
        &DUMMY_KEY,
        &DUMMY_NONCE,
        0,
        0x22, // Command (2) | NewProtocol (0x20)
        init_iv_text.as_bytes(),
    );

    let iv_struct = derive_iv_struct(identity);
    let mut hash_input = Vec::with_capacity(6 + iv_struct.len());
    hash_input.push(0x30); // from_server = true
    hash_input.push(2); // PacketType::Command
    hash_input.extend_from_slice(&0u32.to_be_bytes()); // generation_id = 0
    hash_input.extend_from_slice(&iv_struct);
    let digest = Sha256::digest(&hash_input);
    let mut session_key = [0u8; BLOCK_SIZE];
    session_key.copy_from_slice(&digest[..BLOCK_SIZE]);
    // packet_id = 1
    session_key[0] ^= 0;
    session_key[1] ^= 1;
    let session_nonce = &digest[BLOCK_SIZE..32];

    let escaped_nick = tsclient_rs::escape(nickname).0;
    let initserver_text =
        format!("initserver virtualserver_name=Test aclid=1 client_nickname={escaped_nick}");
    let initserver_pkt = build_s2c_packet(
        &session_key,
        session_nonce,
        1,
        0x22,
        initserver_text.as_bytes(),
    );
    (init_iv_pkt, initserver_pkt)
}

struct HandshakeFakeSocket {
    init_iv_pkt: Vec<u8>,
    initserver_pkt: Vec<u8>,
    initserver_sent: AtomicBool,
    inbound_tx: mpsc::UnboundedSender<Vec<u8>>,
    inbound_rx: AsyncMutex<mpsc::UnboundedReceiver<Vec<u8>>>,
    peer: Mutex<Option<SocketAddr>>,
}

#[async_trait::async_trait]
impl DatagramSocket for HandshakeFakeSocket {
    async fn connect(&self, addr: SocketAddr) -> std::io::Result<()> {
        *self.peer.lock() = Some(addr);
        let _ = self.inbound_tx.send(self.init_iv_pkt.clone());
        Ok(())
    }

    async fn send(&self, buf: &[u8]) -> std::io::Result<usize> {
        // Once the client sends its encrypted `clientinit` (PacketType::Command = 2),
        // it has finished `init_crypto` and switched to the session key.
        if buf.len() >= 13
            && (buf[12] & 0x0f) == 2
            && !self.initserver_sent.swap(true, Ordering::AcqRel)
        {
            let _ = self.inbound_tx.send(self.initserver_pkt.clone());
        }
        Ok(buf.len())
    }

    async fn recv(&self, buf: &mut [u8]) -> std::io::Result<usize> {
        let mut rx = self.inbound_rx.lock().await;
        match rx.recv().await {
            Some(pkt) => {
                let n = pkt.len().min(buf.len());
                buf[..n].copy_from_slice(&pkt[..n]);
                Ok(n)
            }
            None => std::future::pending().await,
        }
    }

    fn local_addr(&self) -> std::io::Result<SocketAddr> {
        Ok(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 40000))
    }

    fn peer_addr(&self) -> std::io::Result<SocketAddr> {
        self.peer
            .lock()
            .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::NotConnected, "not connected"))
    }
}

/// Construct a `tsclient_rs::Client` and complete a real in-memory encrypted handshake
/// so `client.status() == ClientStatus::Connected` and `LineMiddleware` / `exec*` work.
pub(crate) async fn connected_test_client_with_identity(
    identity: Identity,
    nickname: &str,
    mut options: ClientOptions,
) -> Client {
    let (init_iv_pkt, initserver_pkt) = build_handshake_packets(&identity, nickname);
    let factory: SocketFactory = Arc::new(move |_family| {
        let (inbound_tx, inbound_rx) = mpsc::unbounded_channel();
        Ok(Arc::new(HandshakeFakeSocket {
            init_iv_pkt: init_iv_pkt.clone(),
            initserver_pkt: initserver_pkt.clone(),
            initserver_sent: AtomicBool::new(false),
            inbound_tx,
            inbound_rx: AsyncMutex::new(inbound_rx),
            peer: Mutex::new(None),
        }) as Arc<dyn DatagramSocket>)
    });
    options.socket_factory = Some(factory);
    let mut client = Client::new(
        identity,
        "127.0.0.1:9987".to_string(),
        nickname.to_string(),
        options,
    )
    .expect("valid test ClientOptions");
    client
        .connect()
        .await
        .expect("in-memory handshake succeeds");
    client
}

pub(crate) async fn connected_test_client(nickname: &str, options: ClientOptions) -> Client {
    let identity = tsclient_rs::generate_identity_sync(0).expect("level 0 identity");
    connected_test_client_with_identity(identity, nickname, options).await
}
