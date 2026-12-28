use argon2::{Algorithm, Argon2, Params, Version};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use chacha20poly1305::{
    aead::{Aead, Payload},
    KeyInit, XChaCha20Poly1305, XNonce,
};
use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

// Compatible with the previous Dart envelope; never generate a user password.
pub const HEADER: &str = "PocketSSH:1:argon2id-19456-2-1:xchacha20poly1305";
#[derive(Serialize, Deserialize)]
struct Envelope {
    format: String,
    salt: String,
    #[serde(rename = "box")]
    packed: String,
}
fn derive(password: &str, salt: &[u8]) -> Result<Zeroizing<[u8; 32]>, String> {
    if password.is_empty() || salt.len() != 16 {
        return Err("请输入加密密码".into());
    }
    let mut key = Zeroizing::new([0; 32]);
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(19456, 2, 1, Some(32)).map_err(|_| "密钥参数无效")?,
    )
    .hash_password_into(password.as_bytes(), salt, &mut *key)
    .map_err(|_| "密码派生失败")?;
    Ok(key)
}
pub fn encrypt(clear: &[u8], password: &str) -> Result<Vec<u8>, String> {
    if clear.len() > MAX {
        return Err("同步资料超过 32 MiB".into());
    }
    let mut salt = [0u8; 16];
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut salt);
    OsRng.fill_bytes(&mut nonce);
    let key = derive(password, &salt)?;
    let aad = [HEADER.as_bytes(), &salt].concat();
    let cipher = XChaCha20Poly1305::new_from_slice(&*key)
        .map_err(|_| "密钥无效")?
        .encrypt(
            XNonce::from_slice(&nonce),
            Payload {
                msg: clear,
                aad: &aad,
            },
        )
        .map_err(|_| "加密失败")?;
    serde_json::to_vec(&Envelope {
        format: HEADER.into(),
        salt: B64.encode(salt),
        packed: B64.encode([nonce.to_vec(), cipher].concat()),
    })
    .map_err(|_| "加密封装失败".into())
}
pub const MAX: usize = 32 * 1024 * 1024;
pub fn decrypt(bytes: &[u8], password: &str) -> Result<Zeroizing<Vec<u8>>, String> {
    if bytes.len() > MAX {
        return Err("远端资料过大".into());
    }
    let env: Envelope = serde_json::from_slice(bytes).map_err(|_| "加密格式无效")?;
    if env.format != HEADER {
        return Err("不支持的加密格式".into());
    }
    let salt = B64.decode(env.salt).map_err(|_| "盐无效")?;
    let packed = B64.decode(env.packed).map_err(|_| "密文无效")?;
    if packed.len() < 40 {
        return Err("密文无效".into());
    }
    let key = derive(password, &salt)?;
    let aad = [HEADER.as_bytes(), &salt].concat();
    XChaCha20Poly1305::new_from_slice(&*key)
        .map_err(|_| "密钥无效")?
        .decrypt(
            XNonce::from_slice(&packed[..24]),
            Payload {
                msg: &packed[24..],
                aad: &aad,
            },
        )
        .map(Zeroizing::new)
        .map_err(|_| "加密密码错误或资料已损坏".into())
}
// V4 binary envelopes. Authenticate the format and the object class separately.
// Index keys use the same password derivation as V3. Body keys are random and
// live only in the authenticated index, so opening N notes needs just one KDF.
const INDEX: &[u8] = b"PocketSSH:4:index:deflate01";
const NOTE: &[u8] = b"PocketSSH:4:note:deflate01";
const BAD: &str = "加密密码错误或资料已损坏";
fn seal_v4(clear: &[u8], key: &[u8; 32], aad: &[u8]) -> Result<Vec<u8>, String> {
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);
    let compressed = Zeroizing::new(miniz_oxide::deflate::compress_to_vec(clear, 4));
    let ciphertext = XChaCha20Poly1305::new(key.into())
        .encrypt(
            XNonce::from_slice(&nonce),
            Payload {
                msg: &compressed,
                aad,
            },
        )
        .map_err(|_| BAD)?;
    Ok([&nonce[..], &ciphertext].concat())
}
fn open_v4(
    bytes: &[u8],
    key: &[u8; 32],
    aad: &[u8],
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>, String> {
    if bytes.len() < 40 || bytes.len() > MAX {
        return Err(BAD.into());
    }
    let packed = Zeroizing::new(
        XChaCha20Poly1305::new(key.into())
            .decrypt(
                XNonce::from_slice(&bytes[..24]),
                Payload {
                    msg: &bytes[24..],
                    aad,
                },
            )
            .map_err(|_| BAD)?,
    );
    miniz_oxide::inflate::decompress_to_vec_with_limit(&packed, limit)
        .map(Zeroizing::new)
        .map_err(|_| BAD.into())
}
pub fn seal_index(clear: &[u8], password: &str) -> Result<Vec<u8>, String> {
    if clear.len() > MAX {
        return Err("同步资料超过 32 MiB".into());
    }
    let salt = rand::random::<[u8; 16]>();
    let header = [INDEX, &salt].concat();
    let sealed = seal_v4(clear, &*derive(password, &salt)?, &header)?;
    if sealed.len() + header.len() > MAX {
        return Err("加密后资料超过 32 MiB".into());
    }
    Ok([header, sealed].concat())
}
pub fn open_index(bytes: &[u8], password: &str) -> Result<Zeroizing<Vec<u8>>, String> {
    let n = INDEX.len() + 16;
    if !bytes.starts_with(INDEX) || bytes.len() < n + 40 || bytes.len() > MAX {
        return Err(BAD.into());
    }
    open_v4(
        &bytes[n..],
        &*derive(password, &bytes[INDEX.len()..n])?,
        &bytes[..n],
        MAX,
    )
}
pub fn seal_note(bytes: &[u8], key: &[u8; 32]) -> Result<Vec<u8>, String> {
    seal_v4(bytes, key, NOTE)
}
pub fn open_note(bytes: &[u8], key: &[u8; 32]) -> Result<Zeroizing<Vec<u8>>, String> {
    open_v4(bytes, key, NOTE, 2 * 1024 * 1024)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn roundtrip_wrong_password_and_tamper() {
        let password = B64.encode(rand::random::<[u8; 24]>());
        let secret = Zeroizing::new(rand::random::<[u8; 32]>().to_vec());
        let bytes = encrypt(&secret, &password).unwrap();
        assert_eq!(&*decrypt(&bytes, &password).unwrap(), &*secret);
        assert!(decrypt(&bytes, &B64.encode(rand::random::<[u8; 24]>())).is_err());
        let mut env: Envelope = serde_json::from_slice(&bytes).unwrap();
        let mut data = B64.decode(&env.packed).unwrap();
        data[25] ^= 1;
        env.packed = B64.encode(data);
        assert!(decrypt(&serde_json::to_vec(&env).unwrap(), &password).is_err());
    }
}
