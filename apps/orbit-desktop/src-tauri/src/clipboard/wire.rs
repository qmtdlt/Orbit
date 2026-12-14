//! Wire format and authenticated peer channel. A new pair of traffic keys is
//! derived for every socket. No application data is sent before both proofs.
use super::*;
use ring::{
    aead::{Aad, LessSafeKey, Nonce, UnboundKey, CHACHA20_POLY1305},
    agreement, hkdf,
    rand::SystemRandom,
    signature::{self, KeyPair},
};
use sha2::{Digest, Sha256};
use std::io::{self, Read, Write};

const CONTEXT: &str = "orbit-clip-v1";
const MAX_FRAME: usize = 524288;

#[derive(Serialize, Deserialize)]
struct Hello {
    key: String,
    ephemeral: String,
}
#[derive(Deserialize)]
struct Proof {
    signature: String,
}

#[derive(Deserialize)]
pub(super) struct Identity {
    secret: String,
    envelope: Envelope,
}
#[derive(Deserialize)]
struct Envelope {
    payload: String,
    signature: String,
}
#[derive(Deserialize)]
struct Roster {
    root: String,
    clients: Vec<Member>,
}
#[derive(Deserialize)]
struct Member {
    key: String,
}

pub(super) struct Credentials {
    root: String,
    pub key: String,
    pair: signature::Ed25519KeyPair,
}

fn decode_key(key: &str) -> Option<[u8; 32]> {
    let bytes: [u8; 32] = STANDARD.decode(key).ok()?.try_into().ok()?;
    (STANDARD.encode(bytes) == key).then_some(bytes)
}

fn verify(key: &str, bytes: &[u8], proof: &str) -> Option<()> {
    signature::UnparsedPublicKey::new(&signature::ED25519, decode_key(key)?)
        .verify(bytes, &STANDARD.decode(proof).ok()?)
        .ok()
}

impl Identity {
    pub(super) fn credentials(self, allowed: &HashMap<String, Target>) -> Option<Credentials> {
        let payload = STANDARD.decode(self.envelope.payload).ok()?;
        if payload.len() > 96 * 1024 {
            return None;
        }
        let roster: Roster = serde_json::from_slice(&payload).ok()?;
        verify(&roster.root, &payload, &self.envelope.signature)?;
        let pair =
            signature::Ed25519KeyPair::from_seed_unchecked(&decode_key(&self.secret)?).ok()?;
        let key = STANDARD.encode(pair.public_key().as_ref());
        let member = |k: &str| k == roster.root || roster.clients.iter().any(|m| m.key == k);
        if !member(&key)
            || allowed
                .keys()
                .any(|k| k == &key || !member(k) || decode_key(k).is_none())
        {
            return None;
        }
        Some(Credentials {
            root: roster.root,
            key,
            pair,
        })
    }
}

fn read_frame(stream: &mut TcpStream, limit: usize) -> Option<Vec<u8>> {
    let mut header = [0; 4];
    stream.read_exact(&mut header).ok()?;
    let n = u32::from_be_bytes(header) as usize;
    if n == 0 || n > limit {
        return None;
    }
    let mut frame = vec![0; n];
    stream.read_exact(&mut frame).ok()?;
    Some(frame)
}

fn write_frame(stream: &mut TcpStream, data: &[u8]) -> io::Result<()> {
    stream.write_all(&(data.len() as u32).to_be_bytes())?;
    stream.write_all(data)
}

struct Output;
impl hkdf::KeyType for Output {
    fn len(&self) -> usize {
        64
    }
}

pub(super) struct Cipher {
    key: LessSafeKey,
    index: u64,
}
impl Cipher {
    fn new(key: &[u8]) -> Option<Self> {
        Some(Self {
            key: LessSafeKey::new(UnboundKey::new(&CHACHA20_POLY1305, key).ok()?),
            index: 0,
        })
    }
    fn nonce(&mut self) -> Option<Nonce> {
        let mut bytes = [0; 12];
        bytes[4..].copy_from_slice(&self.index.to_be_bytes());
        self.index = self.index.checked_add(1)?;
        Some(Nonce::assume_unique_for_key(bytes))
    }
    pub fn read(&mut self, stream: &mut TcpStream) -> Option<Value> {
        let mut frame = read_frame(stream, MAX_FRAME)?;
        let nonce = self.nonce()?;
        let plain = self
            .key
            .open_in_place(nonce, Aad::empty(), &mut frame)
            .ok()?;
        serde_json::from_slice(plain).ok()
    }
    pub fn write(&mut self, stream: &mut TcpStream, msg: Value) -> Option<()> {
        let mut frame = serde_json::to_vec(&msg).ok()?;
        if frame.len() + 16 > MAX_FRAME {
            return None;
        }
        let nonce = self.nonce()?;
        self.key
            .seal_in_place_append_tag(nonce, Aad::empty(), &mut frame)
            .ok()?;
        write_frame(stream, &frame).ok()
    }
}

pub(super) fn handshake(
    stream: &mut TcpStream,
    node: &Node,
    expected: Option<&str>,
    lan: bool,
) -> Option<(String, Cipher, Cipher)> {
    // Winsock accepts inherit the listener's nonblocking mode. Both the
    // handshake and subsequent frames use blocking read_exact/write_all.
    stream.set_nonblocking(false).ok()?;
    stream.set_nodelay(true).ok()?;
    stream.set_read_timeout(Some(Duration::from_secs(6))).ok()?;
    stream
        .set_write_timeout(Some(Duration::from_secs(12)))
        .ok()?;
    let identity = &node.identity;
    let private =
        agreement::EphemeralPrivateKey::generate(&agreement::X25519, &SystemRandom::new()).ok()?;
    let ours = Hello {
        key: identity.key.clone(),
        ephemeral: STANDARD.encode(private.compute_public_key().ok()?.as_ref()),
    };
    write_frame(stream, &serde_json::to_vec(&ours).ok()?).ok()?;
    let theirs: Hello = serde_json::from_slice(&read_frame(stream, 4096)?).ok()?;
    if expected.is_some_and(|k| k != theirs.key) || !node.targets.get(&theirs.key)?.permits(lan) {
        return None;
    }
    let first = expected.is_some();
    let (a, b) = if first {
        (&ours, &theirs)
    } else {
        (&theirs, &ours)
    };
    let transcript = format!(
        "{CONTEXT}:{}:{}:{}:{}:{}",
        identity.root, a.key, a.ephemeral, b.key, b.ephemeral
    );
    let other =
        agreement::UnparsedPublicKey::new(&agreement::X25519, decode_key(&theirs.ephemeral)?);
    let signature = STANDARD.encode(identity.pair.sign(transcript.as_bytes()).as_ref());
    write_frame(
        stream,
        &serde_json::to_vec(&json!({"signature":signature})).ok()?,
    )
    .ok()?;
    let proof: Proof = serde_json::from_slice(&read_frame(stream, 4096)?).ok()?;
    verify(&theirs.key, transcript.as_bytes(), &proof.signature)?;
    let salt = hkdf::Salt::new(hkdf::HKDF_SHA256, &Sha256::digest(transcript.as_bytes()));
    let prk = agreement::agree_ephemeral(private, &other, |secret| salt.extract(secret)).ok()?;
    let mut keys = [0; 64];
    prk.expand(&[CONTEXT.as_bytes()], Output)
        .ok()?
        .fill(&mut keys)
        .ok()?;
    let (send, receive) = keys.split_at(32);
    let (tx, rx) = if first {
        (send, receive)
    } else {
        (receive, send)
    };
    stream
        .set_read_timeout(Some(Duration::from_secs(60)))
        .ok()?;
    Some((theirs.key, Cipher::new(tx)?, Cipher::new(rx)?))
}
