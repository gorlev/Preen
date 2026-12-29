// SPDX-License-Identifier: GPL-3.0-or-later
//! Signing for push notifications: a distribution certificate and an Ad Hoc
//! profile. The servers of an app send to its production environment, which
//! Apple allows only with these. A paid team is needed for both.
//!
//! The older addresses in the rest of this module know development signing
//! only, so everything here goes through the newer ones that Xcode uses. Their
//! names and values are those of Apple's App Store Connect API.

use super::*;
use isideload::dev::v1::v1_dev_url;

pub(super) const PUSH: &str = "aps-environment";

/// A certificate that runs out sooner than this is replaced when an app is
/// signed: no profile lasts longer than its certificate.
const RENEWAL_WINDOW: f64 = 14.0 * 86_400.0;
const DAY: f64 = 86_400.0;

/// The certificate an Ad Hoc profile is made for.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct DistributionCertificate {
    /// Apple's name for it, not its serial.
    id: String,
    serial: String,
    expires_at: f64,
}

/// One of the team's distribution certificates.
struct Listed {
    id: String,
    certificate: Certificate,
}

impl Listed {
    fn expires_at(&self) -> f64 {
        let validity = &self.certificate.tbs_certificate.validity;
        validity.not_after.to_unix_duration().as_secs_f64()
    }

    fn summary(&self) -> DistributionCertificate {
        DistributionCertificate {
            id: self.id.clone(),
            serial: serial_of(&self.certificate),
            expires_at: self.expires_at(),
        }
    }
}

// MARK: - Requests

/// Sends a request and returns Apple's answer, null when it has no body.
/// Reading and deleting are sent as POST too and name the method they mean.
async fn send(
    developer: &mut DeveloperSession,
    method: Option<&'static str>,
    path: &str,
    body: Value,
) -> Result<Value, Report> {
    let mut headers = developer.v1_headers().await?;
    if let Some(method) = method {
        headers.insert(
            "X-HTTP-Method-Override",
            reqwest::header::HeaderValue::from_static(method),
        );
    }
    let response = developer
        .get_grandslam_client()
        .post(&v1_dev_url(path))?
        .headers(headers)
        .json(&body)
        .send()
        .await?;
    let status = response.status();
    if status.as_u16() == 401 {
        response.error_for_status()?;
        return Ok(Value::Null);
    }
    let text = response
        .text()
        .await
        .context("Failed to read Apple's answer")?;
    let answer = serde_json::from_str(&text).unwrap_or(Value::Null);
    if let Some(error) = refusal(&answer) {
        return Err(error);
    }
    if !status.is_success() {
        return Err(local(Failure::other(format!(
            "Apple answered with status {}",
            status.as_u16()
        ))));
    }
    Ok(answer)
}

/// The error in an answer, if there is one.
fn refusal(answer: &Value) -> Option<Report> {
    let error = answer.get("errors")?.get(0)?;
    let text = ["detail", "title"]
        .iter()
        .find_map(|key| error[key].as_str())
        .unwrap_or("unknown error")
        .to_string();
    Some(match error["resultCode"].as_i64() {
        Some(code) => SideloadError::DeveloperError(code, text).into(),
        None => local(Failure::other(text)),
    })
}

fn query(team: &DeveloperTeam, filters: &[(&str, &str)]) -> Value {
    let mut text = format!("teamId={}&limit=200", team.team_id);
    for (name, value) in filters {
        text += &format!("&{}={}", percent_encoded(name), percent_encoded(value));
    }
    json!({ "urlEncodedQueryParams": text })
}

fn percent_encoded(text: &str) -> String {
    text.bytes()
        .map(|byte| match byte {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                char::from(byte).to_string()
            }
            _ => format!("%{byte:02X}"),
        })
        .collect()
}

fn items(answer: &Value) -> &[Value] {
    answer["data"].as_array().map(Vec::as_slice).unwrap_or(&[])
}

fn decoded(base64: &Value) -> Option<Vec<u8>> {
    let text: String = base64.as_str()?.split_whitespace().collect();
    let data = plist::Data::from_xml_format(&text).ok()?;
    Some(data.into())
}

// MARK: - Certificate

fn listed(item: &Value) -> Option<Listed> {
    let content = decoded(&item["attributes"]["certificateContent"])?;
    Some(Listed {
        id: item["id"].as_str()?.to_string(),
        certificate: Certificate::from_der(&content).ok()?,
    })
}

/// The certificate that lasts longest among those one of the keys belongs to
/// and that are still valid at `now`.
fn best<'a>(
    certificates: Vec<Listed>,
    keys: &'a [RsaPrivateKey],
    now: f64,
) -> Option<(Listed, &'a RsaPrivateKey)> {
    certificates
        .into_iter()
        .filter(|listed| listed.expires_at() > now)
        .filter_map(|listed| {
            let (_, key) = matching_certificate([listed.certificate.clone()], keys)?;
            Some((listed, key))
        })
        .max_by(|(a, _), (b, _)| a.expires_at().total_cmp(&b.expires_at()))
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs_f64())
        .unwrap_or(0.0)
}

async fn find(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    keys: &[RsaPrivateKey],
) -> Result<Option<(Listed, RsaPrivateKey)>, Report> {
    let types = ("filter[certificateType]", "DISTRIBUTION,IOS_DISTRIBUTION");
    let answer = send(
        developer,
        Some("GET"),
        "certificates",
        query(team, &[types]),
    )
    .await?;
    let certificates = items(&answer).iter().filter_map(listed).collect();
    Ok(best(certificates, keys, now()).map(|(listed, key)| (listed, key.clone())))
}

/// The distribution certificate that belongs to one of the stored keys. It is
/// only looked up.
pub(super) async fn existing_certificate(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    keys: &[RsaPrivateKey],
) -> Result<DistributionCertificate, Report> {
    note("provisioning: the distribution certificate");
    let found = find(developer, team, keys).await?;
    found
        .map(|(listed, _)| listed.summary())
        .ok_or_else(|| local(certificate_missing()))
}

/// The distribution certificate to sign with. One is requested, for the first
/// of the keys, when none of them has one yet or it is about to run out.
/// Nothing is ever revoked.
pub(super) async fn identity(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    keys: &[RsaPrivateKey],
) -> Result<(CertificateIdentity, DistributionCertificate), Report> {
    note("provisioning: the distribution certificate");
    let found = find(developer, team, keys).await?;
    let (listed, key) = match found {
        Some(found) if found.0.expires_at() > now() + RENEWAL_WINDOW => found,
        found => {
            let key = keys.first().ok_or_else(|| local(certificate_missing()))?;
            note("provisioning: requesting a distribution certificate");
            match (request_certificate(developer, team, key).await, found) {
                (Ok(listed), _) => (listed, key.clone()),
                // Better the old one for as long as it lasts.
                (Err(report), Some(found))
                    if classify(&report).kind == Kind::DistributionCertificateLimit =>
                {
                    found
                }
                (Err(report), _) => return Err(report),
            }
        }
    };
    let summary = listed.summary();
    let identity = CertificateIdentity {
        machine_id: String::new(),
        machine_name: MACHINE_NAME.to_string(),
        private_key: key,
        certificate: listed.certificate,
    };
    Ok((identity, summary))
}

async fn request_certificate(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    key: &RsaPrivateKey,
) -> Result<Listed, Report> {
    let body = json!({ "data": { "type": "certificates", "attributes": {
        "teamId": team.team_id,
        "certificateType": "DISTRIBUTION",
        "csrContent": signing_request(key)?,
    }}});
    let answer = send(developer, None, "certificates", body)
        .await
        .map_err(|report| {
            let failure = classify(&report);
            if is_limit(&failure) {
                local(Failure {
                    kind: Kind::DistributionCertificateLimit,
                    ..failure
                })
            } else {
                report
            }
        })?;
    listed(&answer["data"])
        .ok_or_else(|| local(Failure::other("Apple sent no distribution certificate")))
}

/// Whether Apple turned a certificate down because the team has enough.
fn is_limit(failure: &Failure) -> bool {
    let message = failure.message.to_lowercase();
    failure.kind == Kind::CertificateLimit
        || message.contains("already have a current")
        || message.contains("maximum number of certificates")
}

fn signing_request(key: &RsaPrivateKey) -> Result<String, Report> {
    use rsa::pkcs8::{EncodePrivateKey, LineEnding};
    let pair = rcgen::KeyPair::from_pkcs8_pem_and_sign_algo(
        &key.to_pkcs8_pem(LineEnding::LF)?,
        &rcgen::PKCS_RSA_SHA256,
    )?;
    let mut params = rcgen::CertificateParams::new(vec![])?;
    let mut name = rcgen::DistinguishedName::new();
    name.push(rcgen::DnType::CommonName, MACHINE_NAME);
    params.distinguished_name = name;
    Ok(params.serialize_request(&pair)?.pem()?)
}

/// The stored keys, the account's own first. It is made if there is none yet;
/// the development certificate uses the same one.
pub(super) fn signing_keys(storage: &Path, email: &str) -> Result<Vec<RsaPrivateKey>, Report> {
    use rsa::{pkcs8::EncodePrivateKey, rand_core::OsRng};
    let files = certificate_storage(storage);
    let name = certificate_key_name(email);
    let mut keys = readable_keys(storage).map_err(local)?;
    let own = match files.retrieve_data(&name)? {
        Some(bytes) => RsaPrivateKey::from_pkcs8_der(&bytes)?,
        None => {
            let key = RsaPrivateKey::new(&mut OsRng, 2048)?;
            files.store_data(&name, key.to_pkcs8_der()?.as_bytes())?;
            key
        }
    };
    keys.retain(|key| *key != own);
    keys.insert(0, own);
    Ok(keys)
}

// MARK: - Profile

/// The Ad Hoc profile of an App ID, for all of the team's iPhones and iPads.
/// The one made before is used again while it still fits.
pub(super) async fn profile(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
    certificate: &DistributionCertificate,
    app_id: &AppId,
    wanted: &[String],
) -> Result<Profile, Report> {
    let team = &request.team;
    // Apple wants every name only once.
    let name = format!("Preen Ad Hoc: {}", app_id.identifier);
    let filters = [("filter[name]", name.as_str())];
    let answer = send(developer, Some("GET"), "profiles", query(team, &filters)).await?;
    for item in items(&answer) {
        // The filter also finds longer names.
        if item["attributes"]["name"].as_str() != Some(name.as_str()) {
            continue;
        }
        let known = item["attributes"]["profileState"] == "ACTIVE";
        if let Some(profile) = made_profile(item).filter(|_| known) {
            if fits(&read_profile(&profile)?, certificate, &request.udid, wanted) {
                return Ok(profile);
            }
        }
        if let Some(id) = item["id"].as_str() {
            let body = query(team, &[]);
            send(developer, Some("DELETE"), &format!("profiles/{id}"), body).await?;
        }
    }

    note("provisioning: making an Ad Hoc profile");
    let bundle = developer
        .v1_get_app_id(team, app_id)
        .await?
        .ok_or_else(|| local(Failure::other("Apple does not list the App ID")))?;
    let answer = send(developer, Some("GET"), "devices", query(team, &[])).await?;
    let body = json!({ "data": {
        "type": "profiles",
        "attributes": {
            "teamId": team.team_id,
            "name": name,
            "profileType": "IOS_APP_ADHOC",
        },
        "relationships": {
            "bundleId": { "data": { "type": "bundleIds", "id": bundle.id } },
            "certificates": { "data": [{ "type": "certificates", "id": certificate.id }] },
            "devices": { "data": usable_devices(&answer) },
        },
    }});
    let answer = send(developer, None, "profiles", body).await?;
    let profile = made_profile(&answer["data"])
        .ok_or_else(|| local(Failure::other("Apple sent no Ad Hoc profile")))?;
    if !lists_device(&read_profile(&profile)?, &request.udid) {
        return Err(local(Failure::other(
            "Apple has not added this device to the profile yet; try again later",
        )));
    }
    Ok(profile)
}

/// The iPhones and iPads that may be in a profile.
fn usable_devices(answer: &Value) -> Vec<Value> {
    items(answer)
        .iter()
        .filter(|item| {
            let attributes = &item["attributes"];
            let class = attributes["deviceClass"].as_str().unwrap_or_default();
            ["IPHONE", "IPAD", "IPOD"].contains(&class) && attributes["status"] != "DISABLED"
        })
        .map(|item| json!({ "type": "devices", "id": item["id"] }))
        .collect()
}

fn lists_device(profile: &crate::local::Profile, udid: &str) -> bool {
    profile
        .devices
        .iter()
        .any(|device| device.eq_ignore_ascii_case(udid))
}

/// Whether an earlier profile does for this device and certificate, and lasts
/// as long as a new one would.
fn fits(
    profile: &crate::local::Profile,
    certificate: &DistributionCertificate,
    udid: &str,
    wanted: &[String],
) -> bool {
    let expires_at = profile.expires_at.as_deref().and_then(date);
    profile.certificate_serials.contains(&certificate.serial)
        && lists_device(profile, udid)
        && missing_entitlements(&profile.entitlements, wanted).is_empty()
        && expires_at.is_some_and(|date| seconds(date) + DAY >= certificate.expires_at)
}

fn date(text: &str) -> Option<plist::Date> {
    plist::Date::from_xml_format(text).ok()
}

fn seconds(date: plist::Date) -> f64 {
    SystemTime::from(date)
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs_f64())
        .unwrap_or(0.0)
}

/// An answer about a profile in the form the older addresses give it.
fn made_profile(item: &Value) -> Option<Profile> {
    let content = decoded(&item["attributes"]["profileContent"])?;
    let contents = crate::local::parse_profile(&content)?;
    Some(Profile {
        date_expire: date(contents.expires_at.as_deref()?)?,
        encoded_profile: plist::Data::new(content),
        filename: String::new(),
        provisioning_profile_id: item["id"].as_str()?.to_string(),
        name: contents.name.unwrap_or_default(),
        status: String::new(),
        r#type: String::new(),
        distribution_method: "adhoc".to_string(),
        pro_pro_platorm: None,
        uuid: contents.uuid.unwrap_or_default(),
        managing_app: None,
        app_id_id: String::new(),
        is_template_profile: false,
        is_team_profile: None,
        is_free_provisioning_profile: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const UDID: &str = "00008110-000A11223344001E";

    fn new_key() -> RsaPrivateKey {
        RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048).unwrap()
    }

    /// An answer about a certificate for `key`, valid until the end of `year`.
    fn certificate(id: &str, key: &RsaPrivateKey, year: i32) -> Value {
        use rsa::pkcs8::{EncodePrivateKey, LineEnding};
        let pem = key.to_pkcs8_pem(LineEnding::LF).unwrap();
        let pair =
            rcgen::KeyPair::from_pkcs8_pem_and_sign_algo(&pem, &rcgen::PKCS_RSA_SHA256).unwrap();
        let mut params = rcgen::CertificateParams::new(vec![]).unwrap();
        params.not_before = rcgen::date_time_ymd(2020, 1, 1);
        params.not_after = rcgen::date_time_ymd(year, 12, 31);
        let made = params.self_signed(&pair).unwrap();
        let content = plist::Data::new(made.der().to_vec()).to_xml_format();
        json!({ "id": id, "attributes": { "certificateContent": content } })
    }

    fn certificates(items: &[Value]) -> Vec<Listed> {
        items.iter().filter_map(listed).collect()
    }

    fn profile_item(devices: &[&str], entitlements: &str) -> Value {
        let devices = devices
            .iter()
            .map(|device| format!("<string>{device}</string>"))
            .collect::<String>();
        let content = format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>\
             <key>UUID</key><string>1111</string><key>Name</key><string>Example</string>\
             <key>ExpirationDate</key><date>2027-12-20T08:30:00Z</date>\
             <key>ProvisionedDevices</key><array>{devices}</array>\
             <key>Entitlements</key><dict>{entitlements}</dict></dict></plist>"
        );
        let content = plist::Data::new(content.into_bytes()).to_xml_format();
        json!({ "id": "P1", "attributes": { "profileContent": content } })
    }

    fn request(entitlements: &[&str], existing: Option<&str>) -> ProvisionRequest {
        ProvisionRequest {
            team: serde_json::from_value(json!({ "teamId": "AB12CD34EF" })).unwrap(),
            udid: UDID.to_string(),
            device_name: String::new(),
            apple_tv: false,
            bundle_id: "com.example.app".to_string(),
            existing_app_id: existing.map(str::to_string),
            app_name: String::new(),
            capabilities: vec![BundleCapabilities {
                suffix: String::new(),
                entitlements: entitlements.iter().map(|name| name.to_string()).collect(),
            }],
            distribution: None,
            output: PathBuf::new(),
        }
    }

    #[test]
    fn only_notifications_need_distribution() {
        assert!(request(&[PUSH], None).needs_distribution());
        assert!(!request(&[WIFI_INFO], None).needs_distribution());
        let mut tv = request(&[PUSH], None);
        tv.apple_tv = true;
        assert!(!tv.needs_distribution());

        let own = Some("com.example.app.AB12CD34EF");
        assert!(request(&[PUSH], None).uses_own_app_id());
        assert!(request(&[PUSH], own).uses_own_app_id());
        assert!(!request(&[PUSH], Some("com.example.other")).uses_own_app_id());
        assert!(!request(&[], own).uses_own_app_id());
    }

    #[test]
    fn questions_are_encoded() {
        let team = request(&[], None).team;
        let filters = [("filter[name]", "Preen Ad Hoc: a.b")];
        assert_eq!(
            query(&team, &filters)["urlEncodedQueryParams"],
            "teamId=AB12CD34EF&limit=200&filter%5Bname%5D=Preen%20Ad%20Hoc%3A%20a.b"
        );
    }

    #[test]
    fn refusals_keep_apples_words() {
        assert!(refusal(&json!({ "data": [] })).is_none());
        let with_code = json!({ "errors": [{ "resultCode": 1100, "title": "Session" }] });
        assert!(is_session_expired(&refusal(&with_code).unwrap()));
        let text = "You already have a current Distribution certificate or a pending \
                    certificate request.";
        let limit = classify(&refusal(&json!({ "errors": [{ "detail": text }] })).unwrap());
        assert_eq!(limit.message, text);
        assert!(is_limit(&limit));
        assert!(!is_limit(&Failure::other("no permission")));
    }

    #[test]
    fn the_longest_valid_certificate_with_a_key_is_used() {
        let (mine, other) = (new_key(), new_key());
        let list = [
            certificate("expired", &mine, 2021),
            certificate("short", &mine, 2030),
            certificate("long", &mine, 2031),
            certificate("theirs", &other, 2035),
            json!({ "id": "broken", "attributes": {} }),
        ];
        let now = 1_767_225_600.0;
        let keys = [mine.clone()];
        let (found, key) = best(certificates(&list), &keys, now).unwrap();
        assert_eq!((found.id.as_str(), key), ("long", &mine));
        assert!(best(certificates(&list[..1]), &keys, now).is_none());
        assert!(best(certificates(&list[3..]), &keys, now).is_none());
        assert!(signing_request(&mine)
            .unwrap()
            .starts_with("-----BEGIN CERTIFICATE REQUEST-----"));
    }

    #[test]
    fn a_key_is_made_once_and_comes_first() {
        let directory =
            std::env::temp_dir().join(format!("preen-distribution-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&directory);
        let made = signing_keys(&directory, "someone@example.com").unwrap();
        assert_eq!(made.len(), 1);
        let others = signing_keys(&directory, "other@example.com").unwrap();
        assert_eq!(others.len(), 2);
        assert_eq!(others[1], made[0]);
        let again = signing_keys(&directory, "someone@example.com").unwrap();
        assert_eq!(again, [made[0].clone(), others[0].clone()]);
        let _ = std::fs::remove_dir_all(&directory);
    }

    #[test]
    fn an_earlier_profile_is_used_only_while_it_fits() {
        let push = format!("<key>{PUSH}</key><string>production</string>");
        let wanted = [PUSH.to_string()];
        let read = |item: &Value| read_profile(&made_profile(item).unwrap()).unwrap();
        let mut profile = read(&profile_item(&[UDID], &push));
        profile.certificate_serials = vec!["AB".to_string()];
        let expires_at = seconds(date("2027-12-20T08:30:00Z").unwrap());
        let mut certificate = DistributionCertificate {
            id: "C1".to_string(),
            serial: "AB".to_string(),
            expires_at,
        };
        assert!(fits(&profile, &certificate, &UDID.to_lowercase(), &wanted));
        assert!(!fits(&profile, &certificate, "other", &wanted));
        assert!(!fits(
            &read(&profile_item(&[UDID], "")),
            &certificate,
            UDID,
            &wanted
        ));
        certificate.expires_at += 30.0 * DAY;
        assert!(!fits(&profile, &certificate, UDID, &wanted));
        certificate.expires_at = expires_at;
        certificate.serial = "CD".to_string();
        assert!(!fits(&profile, &certificate, UDID, &wanted));
        assert!(made_profile(&json!({ "id": "P1", "attributes": {} })).is_none());
    }

    #[test]
    fn profiles_are_for_phones_and_tablets() {
        let device = |id: &str, class: &str, status: &str| json!({ "id": id, "attributes": { "deviceClass": class, "status": status } });
        let answer = json!({ "data": [
            device("1", "IPHONE", "ENABLED"),
            device("2", "IPAD", "DISABLED"),
            device("3", "APPLE_TV", "ENABLED"),
            device("4", "IPAD", "ENABLED"),
        ]});
        assert_eq!(
            usable_devices(&answer),
            [
                json!({ "type": "devices", "id": "1" }),
                json!({ "type": "devices", "id": "4" }),
            ]
        );
    }
}
