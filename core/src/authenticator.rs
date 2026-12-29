//! Standard TOTP generation and strict provisioning URI import. No network access.
use data_encoding::BASE32_NOPAD;
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha2::{Sha256, Sha512};
use zeroize::Zeroizing;
const INVALID: &str = "验证器资料无效";
fn key(item: &Value) -> Result<Zeroizing<Vec<u8>>, String> {
    let secret = item["secret"].as_str().ok_or(INVALID)?;
    if secret.len() > 4096 {
        return Err(INVALID.into());
    }
    let normalized = Zeroizing::new(
        secret
            .chars()
            .filter(|c| !c.is_ascii_whitespace())
            .collect::<String>()
            .to_ascii_uppercase(),
    );
    let decoded = Zeroizing::new(
        BASE32_NOPAD
            .decode(normalized.trim_end_matches('=').as_bytes())
            .map_err(|_| INVALID)?,
    );
    if decoded.len() < 10 || decoded.len() > 512 {
        return Err("验证器密钥长度无效".into());
    }
    Ok(decoded)
}
pub fn validate(item: &Value) -> Result<(), String> {
    if item["issuer"].as_str().is_none_or(|s| s.len() > 1024)
        || item["account"]
            .as_str()
            .is_none_or(|s| s.trim().is_empty() || s.len() > 1024)
        || !matches!(
            item["algorithm"].as_str(),
            Some("SHA1" | "SHA256" | "SHA512")
        )
        || !matches!(item["digits"].as_u64(), Some(6..=8))
        || !matches!(item["period"].as_u64(), Some(1..=300))
    {
        return Err(INVALID.into());
    }
    key(item)?;
    Ok(())
}
pub fn code(item: &Value, timestamp: u64) -> Result<Value, String> {
    validate(item)?;
    let key = key(item)?;
    let period = item["period"].as_u64().ok_or(INVALID)?;
    let counter = (timestamp / period).to_be_bytes();
    macro_rules! digest {
        ($algorithm:ty) => {{
            let mut mac = Hmac::<$algorithm>::new_from_slice(&key).map_err(|_| INVALID)?;
            mac.update(&counter);
            Zeroizing::new(mac.finalize().into_bytes().to_vec())
        }};
    }
    let digest = match item["algorithm"].as_str() {
        Some("SHA1") => digest!(sha1::Sha1),
        Some("SHA256") => digest!(Sha256),
        Some("SHA512") => digest!(Sha512),
        _ => return Err(INVALID.into()),
    };
    let offset = (digest[digest.len() - 1] & 15) as usize;
    let number = u32::from_be_bytes(digest[offset..offset + 4].try_into().map_err(|_| INVALID)?)
        & 0x7fff_ffff;
    let digits = item["digits"].as_u64().ok_or(INVALID)? as u32;
    Ok(
        json!({"code":format!("{:0width$}",number % 10u32.pow(digits),width=digits as usize),"remaining":period-timestamp%period,"period":period}),
    )
}
pub fn export(item: &Value) -> Result<Value, String> {
    validate(item)?;
    // Encode the account as one path segment; query encoding preserves '+' and Unicode.
    let mut uri = url::Url::parse("otpauth://totp/").map_err(|_| INVALID)?;
    uri.path_segments_mut()
        .map_err(|_| INVALID)?
        .push(item["account"].as_str().ok_or(INVALID)?);
    let secret = Zeroizing::new(BASE32_NOPAD.encode(&key(item)?));
    uri.query_pairs_mut()
        .append_pair("secret", &secret)
        .append_pair("issuer", item["issuer"].as_str().ok_or(INVALID)?)
        .append_pair("algorithm", item["algorithm"].as_str().ok_or(INVALID)?)
        .append_pair("digits", &item["digits"].to_string())
        .append_pair("period", &item["period"].to_string());
    Ok(json!({"uri": uri.as_str()}))
}
pub fn import(uri: &str) -> Result<Value, String> {
    if uri.len() > 8192 {
        return Err(INVALID.into());
    }
    let url = url::Url::parse(uri.trim()).map_err(|_| "验证器链接无效")?;
    if url.scheme() != "otpauth"
        || url.host_str() != Some("totp")
        || url.fragment().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return Err("仅支持标准 TOTP 验证器二维码或链接".into());
    }
    // Decode the label without treating '+' as a space.
    let encoded = url.path().trim_start_matches('/').replace('+', "%2B");
    let label = url::form_urlencoded::parse(format!("label={encoded}").as_bytes())
        .next()
        .ok_or(INVALID)?
        .1
        .into_owned();
    let (prefix, account) = label
        .split_once(':')
        .map(|(a, b)| (a.trim(), b.trim()))
        .unwrap_or(("", label.trim()));
    let mut params = std::collections::BTreeMap::new();
    for (k, v) in url.query_pairs() {
        if !matches!(
            k.as_ref(),
            "secret" | "issuer" | "algorithm" | "digits" | "period"
        ) {
            return Err("验证器链接包含不支持的参数".into());
        }
        if params.insert(k.into_owned(), v.into_owned()).is_some() {
            return Err("验证器链接包含重复参数".into());
        }
    }
    let issuer = params.get("issuer").map(|s| s.trim()).unwrap_or(prefix);
    if !prefix.is_empty() && prefix != issuer {
        return Err("验证器服务名称不一致".into());
    }
    let secret = params.get("secret").ok_or("验证器链接缺少密钥")?;
    let digits = params
        .get("digits")
        .map(|s| s.parse::<u64>())
        .transpose()
        .map_err(|_| INVALID)?
        .unwrap_or(6);
    let period = params
        .get("period")
        .map(|s| s.parse::<u64>())
        .transpose()
        .map_err(|_| INVALID)?
        .unwrap_or(30);
    let item = json!({"issuer":issuer,"account":account,"secret":secret.to_ascii_uppercase(),
        "algorithm":params.get("algorithm").map(|s|s.to_ascii_uppercase()).unwrap_or_else(||"SHA1".into()),"digits":digits,"period":period});
    validate(&item)?;
    Ok(json!({"item":item}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rfc6238_public_vectors() {
        // Public RFC 6238 Appendix B test material, never production credentials.
        let times = [
            59,
            1111111109,
            1111111111,
            1234567890,
            2000000000,
            20000000000,
        ];
        let expected = [
            (
                "SHA1",
                20,
                [
                    "94287082", "07081804", "14050471", "89005924", "69279037", "65353130",
                ],
            ),
            (
                "SHA256",
                32,
                [
                    "46119246", "68084774", "67062674", "91819424", "90698825", "77737706",
                ],
            ),
            (
                "SHA512",
                64,
                [
                    "90693936", "25091201", "99943326", "93441116", "38618901", "47863826",
                ],
            ),
        ];
        for (algorithm, len, codes) in expected {
            let public: Vec<u8> = (0..len).map(|i| b'0' + ((i + 1) % 10) as u8).collect();
            let item = json!({"issuer":"RFC test","account":"test","secret":BASE32_NOPAD.encode(&public),"algorithm":algorithm,"digits":8,"period":30});
            for (time, expected) in times.into_iter().zip(codes) {
                assert_eq!(code(&item, time).unwrap()["code"], expected);
            }
            assert_eq!(code(&item, 60).unwrap()["remaining"], 30);
        }
    }
    #[test]
    fn export_preserves_parameters() {
        let secret = BASE32_NOPAD.encode(&rand::random::<[u8; 20]>());
        for algorithm in ["SHA1", "SHA256", "SHA512"] {
            let item = json!({"issuer":"服务 & + /", "account":"用户+test@example.com", "secret":secret,
                "algorithm":algorithm,"digits":8,"period":60});
            let exported = export(&item).unwrap();
            let restored = import(exported["uri"].as_str().unwrap()).unwrap();
            assert_eq!(restored["item"], item);
            assert_eq!(code(&item, 123456).unwrap(), code(&restored["item"], 123456).unwrap());
        }
        assert!(export(&json!({})).is_err());
    }
    #[test]
    fn imports_and_rejects_ambiguous_provisioning() {
        let public = BASE32_NOPAD.encode(&[0u8; 20]);
        let uri = format!("otpauth://totp/Example:alice%2Btest?secret={public}&issuer=Example");
        assert_eq!(import(&uri).unwrap()["item"]["account"], "alice+test");
        for uri in [
            uri.replace("totp", "hotp"),
            format!("{uri}&digits=9"),
            format!("{uri}&issuer=Other"),
            format!("{uri}&counter=1"),
            uri.replace("issuer=Example", "issuer=Other"),
        ] {
            assert!(import(&uri).is_err());
        }
        assert!(!import("otpauth://totp/x?secret=invalid!")
            .unwrap_err()
            .contains("invalid!"));
    }
}
