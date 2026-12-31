//! TeamSpeak 3 官方 `.ini` 身份文件只读解析与严格校验（零新增依赖）。

use std::fmt;
use std::io::Read;
use std::path::Path;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use sha1::{Digest, Sha1};
use tsclient_rs::{Identity, identity_from_string};
use zeroize::Zeroizing;

/// 允许读取的 TS3 `.ini` 身份文件单文件字节上限（64 KiB）。
pub const MAX_TS3_INI_BYTES: usize = 64 * 1024;

/// TeamSpeak 3 身份混淆使用的 128 字节固定 ASCII 静态密钥（前 100 字节参与 XOR）。
const TS3_IDENTITY_OBFUSCATION_KEY: &[u8; 128] = b"b9dfaa7bee6ac57ac7b65f1094a1c155e747327bc2fe5d51c512023fe54a280201004e90ad1daaae1075d53b7d571c30e063b5a62a4a017bb394833aa0983e6e";

/// 混淆表参与 XOR 的最大前缀长度。
const TS3_OBFUSCATION_XOR_LEN: usize = 100;

/// LibTomCrypt 私钥 DER 中的固定 BIT STRING 载荷（7 unused bits + bit 1 = private key）。
const LTC_ECC_PRIVATE_BIT_STRING: [u8; 2] = [0x07, 0x80];

/// P-256 曲线密钥字节宽度。
const P256_KEY_SIZE: usize = 32;

/// TS3 `.ini` 解析错误；所有错误变体严禁携带文件内容、密文、Base64 或私钥片段。
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum Ts3IniError {
    #[error("TS3 identity file exceeds size limit ({max_bytes} bytes)")]
    TooLarge { max_bytes: usize },

    #[error("TS3 identity path is not a readable regular file")]
    UnreadableFile,

    #[error("TS3 identity file is not valid UTF-8")]
    InvalidUtf8,

    #[error("TS3 identity file format is invalid")]
    InvalidFormat,

    #[error("TS3 identity cryptographic key is invalid")]
    InvalidKey,
}

/// 从 TS3 `.ini` 解析出的已验证身份与可选建议昵称。
pub struct ParsedTs3Ini {
    pub identity: Identity,
    pub suggested_nickname: Option<String>,
}

impl fmt::Debug for ParsedTs3Ini {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ParsedTs3Ini")
            .field("identity", &self.identity)
            .field("has_suggested_nickname", &self.suggested_nickname.is_some())
            .finish()
    }
}

/// 读取并解析本地 TS3 `.ini` 身份文件。
///
/// 强制校验常规文件与 64 KiB 字节上限，读取缓冲与中间敏感字节均经 `Zeroizing` 托管。
pub fn parse_ts3_ini_file(path: &Path) -> Result<ParsedTs3Ini, Ts3IniError> {
    let file = std::fs::File::open(path).map_err(|_| Ts3IniError::UnreadableFile)?;
    let metadata = file.metadata().map_err(|_| Ts3IniError::UnreadableFile)?;
    if !metadata.is_file() {
        return Err(Ts3IniError::UnreadableFile);
    }
    if metadata.len() > MAX_TS3_INI_BYTES as u64 {
        return Err(Ts3IniError::TooLarge {
            max_bytes: MAX_TS3_INI_BYTES,
        });
    }

    let initial_cap = (metadata.len().min(MAX_TS3_INI_BYTES as u64) as usize) + 1;
    let mut raw = Zeroizing::new(Vec::with_capacity(initial_cap));
    file.take((MAX_TS3_INI_BYTES + 1) as u64)
        .read_to_end(&mut raw)
        .map_err(|_| Ts3IniError::UnreadableFile)?;
    if raw.len() > MAX_TS3_INI_BYTES {
        return Err(Ts3IniError::TooLarge {
            max_bytes: MAX_TS3_INI_BYTES,
        });
    }

    parse_ts3_ini_bytes(&raw)
}

/// 解析内存中的 TS3 `.ini` 字节流。
pub fn parse_ts3_ini_bytes(raw: &[u8]) -> Result<ParsedTs3Ini, Ts3IniError> {
    if raw.len() > MAX_TS3_INI_BYTES {
        return Err(Ts3IniError::TooLarge {
            max_bytes: MAX_TS3_INI_BYTES,
        });
    }
    let text = std::str::from_utf8(raw).map_err(|_| Ts3IniError::InvalidUtf8)?;
    let text = text.strip_prefix('\u{FEFF}').unwrap_or(text);

    let mut in_identity_section = false;
    let mut raw_identity: Option<Zeroizing<String>> = None;
    let mut suggested_nickname: Option<String> = None;

    for raw_line in text.lines() {
        let line = raw_line.trim_end_matches('\r').trim();
        if line.is_empty() || line.starts_with(';') || line.starts_with('#') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            let section = line[1..line.len() - 1].trim();
            in_identity_section = section.eq_ignore_ascii_case("Identity");
            continue;
        }
        if !in_identity_section {
            continue;
        }
        let Some((raw_key, raw_value)) = line.split_once('=') else {
            return Err(Ts3IniError::InvalidFormat);
        };
        let key = raw_key.trim();
        let value_trimmed = raw_value.trim();

        if key.eq_ignore_ascii_case("identity") {
            if raw_identity.is_some() {
                return Err(Ts3IniError::InvalidFormat);
            }
            let unquoted = strip_outer_quotes(value_trimmed)?;
            raw_identity = Some(Zeroizing::new(unquoted.to_string()));
        } else if key.eq_ignore_ascii_case("nickname") && suggested_nickname.is_none() {
            let unquoted = unquote_ini_text(value_trimmed);
            let trimmed_nick = unquoted.trim();
            if !trimmed_nick.is_empty() {
                suggested_nickname = Some(trimmed_nick.to_string());
            }
        }
    }

    let identity_field = raw_identity.ok_or(Ts3IniError::InvalidFormat)?;
    let identity = decode_ts3_identity_field(&identity_field)?;
    Ok(ParsedTs3Ini {
        identity,
        suggested_nickname,
    })
}

fn strip_outer_quotes(value: &str) -> Result<&str, Ts3IniError> {
    if value.starts_with('"') || value.ends_with('"') {
        if value.len() >= 2 && value.starts_with('"') && value.ends_with('"') {
            Ok(&value[1..value.len() - 1])
        } else {
            Err(Ts3IniError::InvalidFormat)
        }
    } else {
        Ok(value)
    }
}

fn unquote_ini_text(value: &str) -> String {
    if value.len() >= 2 && value.starts_with('"') && value.ends_with('"') {
        let inner = &value[1..value.len() - 1];
        let mut out = String::with_capacity(inner.len());
        let mut chars = inner.chars();
        while let Some(ch) = chars.next() {
            if ch == '\\' {
                match chars.next() {
                    Some('"') => out.push('"'),
                    Some('\\') => out.push('\\'),
                    Some(other) => {
                        out.push('\\');
                        out.push(other);
                    }
                    None => out.push('\\'),
                }
            } else {
                out.push(ch);
            }
        }
        out
    } else {
        value.to_string()
    }
}

fn decode_ts3_identity_field(field: &str) -> Result<Identity, Ts3IniError> {
    let trimmed = field.trim();
    let Some((offset_str, payload_b64)) = trimmed.split_once('V') else {
        return Err(Ts3IniError::InvalidFormat);
    };
    if offset_str.is_empty() || !offset_str.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Ts3IniError::InvalidFormat);
    }
    let offset: u64 = offset_str.parse().map_err(|_| Ts3IniError::InvalidFormat)?;
    let payload_b64 = payload_b64.trim();
    if payload_b64.is_empty() {
        return Err(Ts3IniError::InvalidFormat);
    }

    // 1. 外层标准 Base64 解码
    let mut buf = Zeroizing::new(
        STANDARD
            .decode(payload_b64)
            .map_err(|_| Ts3IniError::InvalidFormat)?,
    );
    if buf.is_empty() {
        return Err(Ts3IniError::InvalidFormat);
    }

    // 2. 若长度 >= 20，按 C strlen 语义截断 buf[20..] 至首个 0x00 计算 SHA-1 并 XOR 回 buf[0..20]
    if buf.len() >= 20 {
        let end = buf[20..]
            .iter()
            .position(|&b| b == 0)
            .map_or(buf.len(), |i| 20 + i);
        let hash = Sha1::digest(&buf[20..end]);
        for (byte, digest_byte) in buf[..20].iter_mut().zip(hash.iter()) {
            *byte ^= *digest_byte;
        }
    }

    // 3. 前 min(100, len) 字节 XOR 固定 128 字节 ASCII 静态密钥
    let xor_len = buf.len().min(TS3_OBFUSCATION_XOR_LEN);
    for (byte, key_byte) in buf[..xor_len]
        .iter_mut()
        .zip(TS3_IDENTITY_OBFUSCATION_KEY.iter())
    {
        *byte ^= *key_byte;
    }

    // 4. 去除末尾连续 0x00，再做标准 Base64 解码得 LibTomCrypt 私有 DER
    while buf.last() == Some(&0) {
        buf.pop();
    }
    if buf.is_empty() {
        return Err(Ts3IniError::InvalidFormat);
    }

    let der = Zeroizing::new(
        STANDARD
            .decode(buf.as_slice())
            .map_err(|_| Ts3IniError::InvalidFormat)?,
    );
    let (x, y, d) = parse_ltc_ecc_private_der(&der)?;

    // 5. 构造 Identity 并严格校验派生公钥与 DER 中的 (x, y) 逐字节一致
    let d_b64 = Zeroizing::new(STANDARD.encode(d.as_slice()));
    let exported = Zeroizing::new(format!("{}:{offset}", d_b64.as_str()));
    let identity = identity_from_string(&exported).map_err(|_| Ts3IniError::InvalidKey)?;

    let (derived_x, derived_y) = parse_ts_public_key_xy(identity.public_key())?;
    if derived_x != x || derived_y != y {
        return Err(Ts3IniError::InvalidKey);
    }

    Ok(identity)
}

const TS_PUBLIC_KEY_BIT_STRING: [u8; 2] = [0x07, 0x00];

/// 严格解析 TeamSpeak 规范 DER 公钥（`Identity::public_key()`）：
/// `SEQUENCE { BIT_STRING([0x07, 0x00]), INTEGER(32), INTEGER(x), INTEGER(y) }`。
fn parse_ts_public_key_xy(
    public_key_b64: &str,
) -> Result<([u8; P256_KEY_SIZE], [u8; P256_KEY_SIZE]), Ts3IniError> {
    let der = STANDARD
        .decode(public_key_b64)
        .map_err(|_| Ts3IniError::InvalidKey)?;
    let (seq_body, consumed) =
        parse_der_tlv_strict(&der, 0x30).map_err(|_| Ts3IniError::InvalidKey)?;
    if consumed != der.len() {
        return Err(Ts3IniError::InvalidKey);
    }

    let mut cursor = 0usize;
    let (bit_string, step) =
        parse_der_tlv_strict(&seq_body[cursor..], 0x03).map_err(|_| Ts3IniError::InvalidKey)?;
    cursor += step;
    if bit_string != TS_PUBLIC_KEY_BIT_STRING {
        return Err(Ts3IniError::InvalidKey);
    }

    let (key_size, step) =
        parse_der_tlv_strict(&seq_body[cursor..], 0x02).map_err(|_| Ts3IniError::InvalidKey)?;
    cursor += step;
    if key_size != [P256_KEY_SIZE as u8] {
        return Err(Ts3IniError::InvalidKey);
    }

    let (x_raw, step) =
        parse_der_tlv_strict(&seq_body[cursor..], 0x02).map_err(|_| Ts3IniError::InvalidKey)?;
    cursor += step;
    let x = parse_der_p256_uint(x_raw).map_err(|_| Ts3IniError::InvalidKey)?;

    let (y_raw, step) =
        parse_der_tlv_strict(&seq_body[cursor..], 0x02).map_err(|_| Ts3IniError::InvalidKey)?;
    cursor += step;
    let y = parse_der_p256_uint(y_raw).map_err(|_| Ts3IniError::InvalidKey)?;

    if cursor != seq_body.len() {
        return Err(Ts3IniError::InvalidKey);
    }
    Ok((x, y))
}

type LtcPrivateKeyParts = (
    [u8; P256_KEY_SIZE],
    [u8; P256_KEY_SIZE],
    Zeroizing<[u8; P256_KEY_SIZE]>,
);

/// 严格解析 LibTomCrypt 私有 ECC DER：
/// `SEQUENCE { BIT_STRING([0x07, 0x80]), INTEGER(32), INTEGER(x), INTEGER(y), INTEGER(d) }`。
fn parse_ltc_ecc_private_der(der: &[u8]) -> Result<LtcPrivateKeyParts, Ts3IniError> {
    let (seq_body, consumed) = parse_der_tlv_strict(der, 0x30)?;
    if consumed != der.len() {
        return Err(Ts3IniError::InvalidFormat);
    }

    let mut cursor = 0usize;

    let (bit_string, step) = parse_der_tlv_strict(&seq_body[cursor..], 0x03)?;
    cursor += step;
    if bit_string != LTC_ECC_PRIVATE_BIT_STRING {
        return Err(Ts3IniError::InvalidFormat);
    }

    let (key_size, step) = parse_der_tlv_strict(&seq_body[cursor..], 0x02)?;
    cursor += step;
    if key_size != [P256_KEY_SIZE as u8] {
        return Err(Ts3IniError::InvalidFormat);
    }

    let (x_raw, step) = parse_der_tlv_strict(&seq_body[cursor..], 0x02)?;
    cursor += step;
    let x = parse_der_p256_uint(x_raw)?;

    let (y_raw, step) = parse_der_tlv_strict(&seq_body[cursor..], 0x02)?;
    cursor += step;
    let y = parse_der_p256_uint(y_raw)?;

    let (d_raw, step) = parse_der_tlv_strict(&seq_body[cursor..], 0x02)?;
    cursor += step;
    let d = Zeroizing::new(parse_der_p256_uint(d_raw)?);

    if cursor != seq_body.len() {
        return Err(Ts3IniError::InvalidFormat);
    }

    Ok((x, y, d))
}

/// 严格解析单个 DER TLV：拒绝不定长、非规范长短编码与越界长度。
fn parse_der_tlv_strict(input: &[u8], expected_tag: u8) -> Result<(&[u8], usize), Ts3IniError> {
    let first_tag = *input.first().ok_or(Ts3IniError::InvalidFormat)?;
    if first_tag != expected_tag {
        return Err(Ts3IniError::InvalidFormat);
    }
    let len_byte = *input.get(1).ok_or(Ts3IniError::InvalidFormat)?;
    let (body_len, header_len) = if len_byte < 0x80 {
        (len_byte as usize, 2usize)
    } else if len_byte == 0x80 {
        // 拒绝 BER 不定长编码
        return Err(Ts3IniError::InvalidFormat);
    } else {
        let count = (len_byte & 0x7f) as usize;
        match count {
            1 => {
                let b1 = *input.get(2).ok_or(Ts3IniError::InvalidFormat)?;
                if b1 < 0x80 {
                    // 可用短形式表示的长度必须用短形式
                    return Err(Ts3IniError::InvalidFormat);
                }
                (b1 as usize, 3usize)
            }
            2 => {
                let b1 = *input.get(2).ok_or(Ts3IniError::InvalidFormat)?;
                let b2 = *input.get(3).ok_or(Ts3IniError::InvalidFormat)?;
                if b1 == 0 {
                    // 拒绝非最小字节表示的前导零长度
                    return Err(Ts3IniError::InvalidFormat);
                }
                (((b1 as usize) << 8) | (b2 as usize), 4usize)
            }
            _ => return Err(Ts3IniError::InvalidFormat),
        }
    };

    let end = header_len
        .checked_add(body_len)
        .ok_or(Ts3IniError::InvalidFormat)?;
    if end > input.len() {
        return Err(Ts3IniError::InvalidFormat);
    }
    Ok((&input[header_len..end], end))
}

/// 严格解析 DER 正整数为定长 32 字节大端无符号整数：
/// 仅当紧随字节 MSB=1 时允许单个前导 `0x00` 符号位，拒绝负数与多余前导零。
fn parse_der_p256_uint(raw: &[u8]) -> Result<[u8; P256_KEY_SIZE], Ts3IniError> {
    if raw.is_empty() {
        return Err(Ts3IniError::InvalidFormat);
    }
    if raw[0] & 0x80 != 0 {
        // DER 最高位为 1 表示负数，非法
        return Err(Ts3IniError::InvalidFormat);
    }
    let stripped = if raw[0] == 0x00 {
        if raw.len() < 2 || raw[1] & 0x80 == 0 {
            return Err(Ts3IniError::InvalidFormat);
        }
        &raw[1..]
    } else {
        raw
    };
    if stripped.is_empty() || stripped.len() > P256_KEY_SIZE {
        return Err(Ts3IniError::InvalidFormat);
    }
    let mut out = [0u8; P256_KEY_SIZE];
    out[P256_KEY_SIZE - stripped.len()..].copy_from_slice(stripped);
    Ok(out)
}

#[cfg(test)]
pub(crate) fn encode_ts3_ini(
    identity: &Identity,
    nickname: Option<&str>,
    trailing_zeros: usize,
) -> String {
    let payload = encode_ts3_identity_field(identity, trailing_zeros);
    let mut out = String::from("[Identity]\nid=FlSpeakTest\n");
    if let Some(nick) = nickname {
        out.push_str(&format!("nickname={nick}\n"));
    }
    out.push_str(&format!("identity=\"{payload}\"\n"));
    out
}

#[cfg(test)]
pub(crate) fn encode_ts3_identity_field(identity: &Identity, trailing_zeros: usize) -> String {
    let der = build_ltc_private_der(identity);
    let mut buf = STANDARD.encode(&der).into_bytes();
    buf.extend(std::iter::repeat_n(0u8, trailing_zeros));
    obfuscate_and_wrap(&mut buf, identity.offset())
}

#[cfg(test)]
fn obfuscate_and_wrap(buf: &mut [u8], offset: u64) -> String {
    let xor_len = buf.len().min(TS3_OBFUSCATION_XOR_LEN);
    for (byte, key_byte) in buf[..xor_len]
        .iter_mut()
        .zip(TS3_IDENTITY_OBFUSCATION_KEY.iter())
    {
        *byte ^= *key_byte;
    }
    if buf.len() >= 20 {
        let end = buf[20..]
            .iter()
            .position(|&b| b == 0)
            .map_or(buf.len(), |i| 20 + i);
        let hash = Sha1::digest(&buf[20..end]);
        for (byte, digest_byte) in buf[..20].iter_mut().zip(hash.iter()) {
            *byte ^= *digest_byte;
        }
    }
    format!("{}V{}", offset, STANDARD.encode(&*buf))
}

#[cfg(test)]
fn build_ltc_private_der(identity: &Identity) -> Vec<u8> {
    let exported = identity.export();
    let (d_b64, _) = exported
        .rsplit_once(':')
        .expect("exported identity contains ':'");
    let d_bytes = STANDARD.decode(d_b64).expect("valid exported d base64");
    let (x, y) =
        parse_ts_public_key_xy(identity.public_key()).expect("valid derived public key DER");
    build_ltc_der_parts(
        &LTC_ECC_PRIVATE_BIT_STRING,
        &[P256_KEY_SIZE as u8],
        &x,
        &y,
        &d_bytes,
    )
}

#[cfg(test)]
fn build_ltc_der_parts(
    bit_string: &[u8],
    size_bytes: &[u8],
    x: &[u8],
    y: &[u8],
    d: &[u8],
) -> Vec<u8> {
    let mut body = Vec::new();
    push_der_tlv(&mut body, 0x03, bit_string);
    push_der_tlv(&mut body, 0x02, size_bytes);
    push_der_uint(&mut body, x);
    push_der_uint(&mut body, y);
    push_der_uint(&mut body, d);
    let mut der = Vec::new();
    push_der_tlv(&mut der, 0x30, &body);
    der
}

#[cfg(test)]
fn push_der_uint(out: &mut Vec<u8>, bytes: &[u8]) {
    let first_non_zero = bytes
        .iter()
        .position(|&b| b != 0)
        .unwrap_or(bytes.len().saturating_sub(1));
    let trimmed = &bytes[first_non_zero..];
    let mut encoded = Vec::with_capacity(trimmed.len() + 1);
    if trimmed.first().is_some_and(|&b| b & 0x80 != 0) {
        encoded.push(0x00);
    }
    encoded.extend_from_slice(trimmed);
    push_der_tlv(out, 0x02, &encoded);
}

#[cfg(test)]
fn push_der_tlv(out: &mut Vec<u8>, tag: u8, body: &[u8]) {
    out.push(tag);
    if body.len() < 0x80 {
        out.push(body.len() as u8);
    } else if body.len() < 0x100 {
        out.push(0x81);
        out.push(body.len() as u8);
    } else {
        out.push(0x82);
        out.push((body.len() >> 8) as u8);
        out.push((body.len() & 0xff) as u8);
    }
    out.extend_from_slice(body);
}

#[cfg(test)]
mod tests {
    use super::*;
    use tsclient_rs::{UidAlgorithm, generate_identity_sync};

    #[test]
    fn roundtrip_preserves_identity_uids_level_and_nickname() {
        let original = generate_identity_sync(8).unwrap();
        let ini = encode_ts3_ini(&original, Some("RaidLeader"), 0);
        let parsed = parse_ts3_ini_bytes(ini.as_bytes()).expect("valid ini should parse");

        assert_eq!(parsed.identity.export(), original.export());
        assert_eq!(
            parsed.identity.uid(UidAlgorithm::Sha1),
            original.uid(UidAlgorithm::Sha1)
        );
        assert_eq!(
            parsed.identity.uid(UidAlgorithm::Sha256),
            original.uid(UidAlgorithm::Sha256)
        );
        assert_eq!(parsed.identity.security_level(), original.security_level());
        assert_eq!(parsed.suggested_nickname.as_deref(), Some("RaidLeader"));
    }

    #[test]
    fn roundtrip_exercises_c_strlen_zero_truncation_in_buf_tail() {
        // Construct a payload where buf[20..] contains an interior 0x00 followed by non-zero
        // bytes BEFORE XOR, or where the XORed tail contains 0x00 at offset >= 20.
        // Specifically: append trailing zeros so that after XOR (positions >= 100 are untouched
        // because xor_len == 100), buf[20..] contains 0x00 bytes AND verify decoding depends on
        // stopping SHA-1 at the FIRST 0x00 (strict C strlen semantics).
        let original = generate_identity_sync(0).unwrap();
        let der = build_ltc_private_der(&original);
        let b64_der = STANDARD.encode(&der);
        assert!(
            b64_der.len() > 100,
            "LTC private DER base64 must exceed 100 bytes"
        );

        // Case 1: trailing 0x00 bytes past index 100 stay 0x00 after XOR, so buf[20..] has 0x00.
        let mut buf_with_zeros = b64_der.as_bytes().to_vec();
        buf_with_zeros.extend_from_slice(&[0u8, 0u8, 0u8]);
        let field = obfuscate_and_wrap(&mut buf_with_zeros, original.offset());
        let ini = format!("[Identity]\nidentity={field}\n");
        let parsed = parse_ts3_ini_bytes(ini.as_bytes()).expect("trailing zeros must roundtrip");
        assert_eq!(parsed.identity.export(), original.export());

        // Case 2: explicitly place a 0x00 byte inside buf[20..100] (by matching the key byte at
        // an index in 20..100, or by checking that hashing the full buf[20..] instead of stopping
        // at the first 0x00 produces a DIFFERENT digest and would fail decoding).
        let mut raw_buf = b64_der.as_bytes().to_vec();
        raw_buf.extend_from_slice(&[0u8, 0u8]);
        let xor_len = raw_buf.len().min(TS3_OBFUSCATION_XOR_LEN);
        for (b, k) in raw_buf[..xor_len]
            .iter_mut()
            .zip(TS3_IDENTITY_OBFUSCATION_KEY.iter())
        {
            *b ^= *k;
        }
        // Confirm at least one zero byte exists in raw_buf[20..] (at the trailing zeros) AND
        // verify that using full slice SHA-1 instead of C-strlen SHA-1 fails to parse.
        let first_zero_in_tail = raw_buf[20..].iter().position(|&b| b == 0).unwrap();
        let strlen_hash = Sha1::digest(&raw_buf[20..20 + first_zero_in_tail]);
        let full_hash = Sha1::digest(&raw_buf[20..]);
        assert_ne!(strlen_hash.as_slice(), full_hash.as_slice());

        let mut wrong_buf = raw_buf.clone();
        for (b, h) in wrong_buf[..20].iter_mut().zip(full_hash.iter()) {
            *b ^= *h;
        }
        let wrong_ini = format!(
            "[Identity]\nidentity=\"{}V{}\"\n",
            original.offset(),
            STANDARD.encode(&wrong_buf)
        );
        assert!(parse_ts3_ini_bytes(wrong_ini.as_bytes()).is_err());

        // Also test an interior 0x00 BEFORE index 100 (where XOR produces 0x00 inside buf[20..100]
        // while non-zero bytes follow it). Find an identity whose DER base64 matches a key byte
        // at some index in 20..100.
        let mut found_interior_zero = false;
        for _ in 0..512 {
            let candidate = generate_identity_sync(0).unwrap();
            let c_der = build_ltc_private_der(&candidate);
            let c_b64 = STANDARD.encode(&c_der);
            let has_match = c_b64
                .as_bytes()
                .iter()
                .enumerate()
                .skip(20)
                .take(80)
                .any(|(i, &b)| b == TS3_IDENTITY_OBFUSCATION_KEY[i]);
            if has_match {
                let ini_text = encode_ts3_ini(&candidate, None, 0);
                let decoded = parse_ts3_ini_bytes(ini_text.as_bytes())
                    .expect("interior XOR-zero before index 100 must roundtrip via C strlen");
                assert_eq!(decoded.identity.export(), candidate.export());
                found_interior_zero = true;
                break;
            }
        }
        assert!(
            found_interior_zero,
            "expected to exercise interior XOR-zero in buf[20..100]"
        );
    }

    #[test]
    fn supports_bom_crlf_comments_case_insensitive_sections_and_quote_variants() {
        let original = generate_identity_sync(0).unwrap();
        let field = encode_ts3_identity_field(&original, 0);

        let ini = format!(
            "\u{FEFF}; leading comment\r\n\
             # hash comment\r\n\
             [Other]\r\n\
             identity=ignored\r\n\
             [iDeNtItY]\r\n\
             id=Default\r\n\
             NiCkNaMe = \"Quoted \\\"Nick\\\"\"\r\n\
             IdEnTiTy = {field}\r\n\
             [Trailing]\r\n\
             nickname=ShouldNotOverride\r\n"
        );
        let parsed = parse_ts3_ini_bytes(ini.as_bytes()).expect("variant ini should parse");
        assert_eq!(parsed.identity.export(), original.export());
        assert_eq!(
            parsed.suggested_nickname.as_deref(),
            Some("Quoted \"Nick\"")
        );

        // Missing optional nickname is allowed.
        let minimal = format!("[Identity]\nidentity=\"{field}\"\n");
        let parsed_min = parse_ts3_ini_bytes(minimal.as_bytes()).unwrap();
        assert_eq!(parsed_min.suggested_nickname, None);
    }

    #[test]
    fn rejects_oversized_non_regular_invalid_utf8_and_malformed_ini() {
        let dir =
            std::env::temp_dir().join(format!("flspeak-ts3-ini-test-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(&dir).unwrap();

        // Directory is not a regular file.
        assert_eq!(
            parse_ts3_ini_file(&dir).unwrap_err(),
            Ts3IniError::UnreadableFile
        );

        // Missing file.
        assert_eq!(
            parse_ts3_ini_file(&dir.join("missing.ini")).unwrap_err(),
            Ts3IniError::UnreadableFile
        );

        // Oversized file (> 64 KiB).
        let big_path = dir.join("big.ini");
        std::fs::write(&big_path, vec![b'a'; MAX_TS3_INI_BYTES + 1]).unwrap();
        assert_eq!(
            parse_ts3_ini_file(&big_path).unwrap_err(),
            Ts3IniError::TooLarge {
                max_bytes: MAX_TS3_INI_BYTES
            }
        );

        // Invalid UTF-8.
        let bad_utf8 = dir.join("bad_utf8.ini");
        std::fs::write(&bad_utf8, [0xff, 0xfe, 0xfd]).unwrap();
        assert_eq!(
            parse_ts3_ini_file(&bad_utf8).unwrap_err(),
            Ts3IniError::InvalidUtf8
        );

        // Unbalanced quotes, missing section, duplicate identity key, bad offset.
        for bad in [
            "[Other]\nidentity=0Vabc\n",
            "[Identity]\nidentity=\"unterminated\n",
            "[Identity]\nnot-a-kv-line\n",
            "[Identity]\nidentity=abcVdef\n",
            "[Identity]\nidentity=0V!!!not-base64!!!\n",
            "[Identity]\nidentity=0Vabc\nidentity=0Vdef\n",
        ] {
            assert!(
                parse_ts3_ini_bytes(bad.as_bytes()).is_err(),
                "must reject {bad:?}"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_malformed_der_and_mismatched_public_key_without_leaking_secrets() {
        let id_a = generate_identity_sync(0).unwrap();
        let id_b = generate_identity_sync(0).unwrap();
        let exported_a = id_a.export();
        let (d_a_b64, _) = exported_a.rsplit_once(':').unwrap();
        let d_a = STANDARD.decode(d_a_b64).unwrap();
        let (pub_a_x, pub_a_y) = parse_ts_public_key_xy(id_a.public_key()).unwrap();
        let (pub_b_x, pub_b_y) = parse_ts_public_key_xy(id_b.public_key()).unwrap();

        let wrap_der = |der: &[u8]| -> String {
            let mut buf = STANDARD.encode(der).into_bytes();
            let field = obfuscate_and_wrap(&mut buf, 0);
            format!("[Identity]\nidentity=\"{field}\"\n")
        };

        // 1. Mismatched (x, y) from id_b with private scalar d from id_a -> InvalidKey.
        let mismatch_der =
            build_ltc_der_parts(&LTC_ECC_PRIVATE_BIT_STRING, &[32], &pub_b_x, &pub_b_y, &d_a);
        let mismatch_ini = wrap_der(&mismatch_der);
        let err = parse_ts3_ini_bytes(mismatch_ini.as_bytes()).unwrap_err();
        assert_eq!(err, Ts3IniError::InvalidKey);
        let err_text = err.to_string();
        assert!(!err_text.contains(d_a_b64));
        assert!(!err_text.contains(&mismatch_ini));

        // 2. Trailing garbage bytes after DER SEQUENCE -> InvalidFormat.
        let mut trailing_der = build_ltc_private_der(&id_a);
        trailing_der.push(0x00);
        assert_eq!(
            parse_ts3_ini_bytes(wrap_der(&trailing_der).as_bytes()).unwrap_err(),
            Ts3IniError::InvalidFormat
        );

        // 3. Indefinite-length DER SEQUENCE (0x30 0x80 ...) -> InvalidFormat.
        let indef_der = vec![0x30, 0x80, 0x00, 0x00];
        assert_eq!(
            parse_ts3_ini_bytes(wrap_der(&indef_der).as_bytes()).unwrap_err(),
            Ts3IniError::InvalidFormat
        );

        // 4. Non-canonical long-form length for short body (< 128) -> InvalidFormat.
        let non_canonical = vec![0x30, 0x81, 0x04, 0x03, 0x02, 0x07, 0x80];
        assert_eq!(
            parse_ts3_ini_bytes(wrap_der(&non_canonical).as_bytes()).unwrap_err(),
            Ts3IniError::InvalidFormat
        );

        // 5. Public-key BIT STRING ([0x07, 0x00]) instead of private ([0x07, 0x80]) -> InvalidFormat.
        let pub_flag_der = build_ltc_der_parts(&[0x07, 0x00], &[32], &pub_a_x, &pub_a_y, &d_a);
        assert_eq!(
            parse_ts3_ini_bytes(wrap_der(&pub_flag_der).as_bytes()).unwrap_err(),
            Ts3IniError::InvalidFormat
        );

        // 6. Redundant leading zero on INTEGER whose next byte has MSB=0 -> InvalidFormat.
        let mut redundant_zero_body = Vec::new();
        push_der_tlv(&mut redundant_zero_body, 0x03, &LTC_ECC_PRIVATE_BIT_STRING);
        push_der_tlv(&mut redundant_zero_body, 0x02, &[32]);
        let mut bad_x = vec![0x00, 0x01];
        bad_x.extend_from_slice(&[0x11; 30]);
        push_der_tlv(&mut redundant_zero_body, 0x02, &bad_x);
        push_der_uint(&mut redundant_zero_body, &pub_a_y);
        push_der_uint(&mut redundant_zero_body, &d_a);
        let mut redundant_der = Vec::new();
        push_der_tlv(&mut redundant_der, 0x30, &redundant_zero_body);
        assert_eq!(
            parse_ts3_ini_bytes(wrap_der(&redundant_der).as_bytes()).unwrap_err(),
            Ts3IniError::InvalidFormat
        );
    }
}
