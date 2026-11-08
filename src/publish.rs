//! `publish`: uploads every `scrapers/<name>/script.lua` to a fyde server as
//! a public script, talking to the server's gRPC APIs directly rather than
//! through `fyde-sdk` (which only consumes scripts: it has no way to author
//! or publish one). Logs in with OPAQUE like the sdk does (same
//! ciphersuite), then, as an admin:
//!
//! - lists every script on the server (`admin.v1` `ListScripts`) to find
//!   the ones already published under each scraper's name;
//! - uploads its logo (`icons.v1` `CreateIcon`);
//! - creates or updates the script (`scripts.v1` `CreateScript` /
//!   `UpdateScript`), which leaves it private;
//! - publishes it (`admin.v1` `SetScriptVisibility`);
//!
//! and logs out at the end, whether publishing succeeded or not.

use std::collections::HashMap;
use std::path::PathBuf;

use anyhow::{Context, Result, anyhow, bail};
use argon2::{Algorithm, Argon2, Params, Version};
use opaque_ke::ciphersuite::CipherSuite;
use opaque_ke::rand::rngs::OsRng;
use opaque_ke::{ClientLogin, ClientLoginFinishParameters, CredentialResponse, Identifiers};
use tonic::metadata::{Ascii, MetadataValue};
use tonic::transport::{Channel, ClientTlsConfig, Endpoint};
use tonic::{Code, Request};

use crate::{ParameterType, PublishArgs, list_scraper_names, load_manifest};

mod proto {
    pub mod users {
        tonic::include_proto!("users.v1");
    }
    pub mod scripts {
        tonic::include_proto!("scripts.v1");
    }
    pub mod icons {
        tonic::include_proto!("icons.v1");
    }
    pub mod admin {
        tonic::include_proto!("admin.v1");
    }
}

use proto::admin::admin_service_client::AdminServiceClient;
use proto::icons::icons_service_client::IconsServiceClient;
use proto::scripts::scripts_service_client::ScriptsServiceClient;
use proto::users::finish_login_response::Result as LoginResult;
use proto::users::users_service_client::UsersServiceClient;

/// The `type` every script under `scrapers/` is published with.
const SCRAPER_TYPE: &str = "scraper";

/// The device name the publish session is opened under, as listed among the
/// account's sessions.
const DEVICE_NAME: &str = "fyde-scripts-publish";

/// `admin.v1`'s largest page.
const ADMIN_PAGE_SIZE: u32 = 100;

/// The OPAQUE ciphersuite of the fyde protocol. Must match
/// `../sdk/src/domains/users/crypto.rs`'s `FydeCipherSuite` (and the
/// server's), or login computes a different key and fails.
struct FydeCipherSuite;

impl CipherSuite for FydeCipherSuite {
    type OprfCs = opaque_ke::Ristretto255;
    type KeyExchange = opaque_ke::TripleDh<opaque_ke::Ristretto255, sha2::Sha512>;
    type Ksf = Argon2<'static>;
}

/// The key-stretching function the sdk registers and logs in with (Argon2id,
/// 64 MiB, 3 iterations, 4 lanes): must match `../sdk`'s `high_effort_ksf`.
fn ksf() -> Argon2<'static> {
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(64 * 1024, 3, 4, None).expect("hardcoded Argon2 parameters are valid"),
    )
}

/// An open session on the server: the channel to it and the bearer token
/// every authenticated call carries.
struct Session {
    channel: Channel,
    authorization: MetadataValue<Ascii>,
}

impl Session {
    /// Wraps `message` in a request carrying the session's token.
    fn request<T>(&self, message: T) -> Request<T> {
        let mut request = Request::new(message);
        request
            .metadata_mut()
            .insert("authorization", self.authorization.clone());
        request
    }

    fn admin(&self) -> AdminServiceClient<Channel> {
        AdminServiceClient::new(self.channel.clone())
    }

    fn scripts(&self) -> ScriptsServiceClient<Channel> {
        ScriptsServiceClient::new(self.channel.clone())
    }

    fn icons(&self) -> IconsServiceClient<Channel> {
        IconsServiceClient::new(self.channel.clone())
    }
}

/// Logs into `args.server` as `args.username`, which must be an admin, and
/// publishes every scraper (see the module docs). Updates a script already
/// published under the same name (skipping same-named ones the server won't
/// let this account update) instead of creating a duplicate, so the command
/// can be re-run after editing a script.
pub(crate) async fn publish(args: PublishArgs) -> Result<()> {
    let channel = channel(&args.server)?;
    let (session, is_admin) = login(channel, &args.username, &args.password)
        .await
        .with_context(|| format!("logging into {} as {}", args.server, args.username))?;

    // Close the session whether publishing succeeded or not, so a failed run
    // doesn't leave one open against the account's plan limit. A logout
    // failure after a publishing failure is only logged, to keep the error
    // that actually stopped the run.
    let published = if is_admin {
        publish_scripts(&session).await
    } else {
        Err(anyhow!(
            "{} isn't an admin: only an admin may publish scripts",
            args.username
        ))
    };
    if let Err(err) = logout(&session)
        .await
        .with_context(|| format!("logging out {}", args.username))
    {
        if published.is_ok() {
            return Err(err);
        }
        tracing::warn!("{err:#}");
    }
    published
}

/// A channel to `url`, with TLS (webpki roots) for an `https://` one.
fn channel(url: &str) -> Result<Channel> {
    let mut endpoint =
        Endpoint::from_shared(url.to_string()).with_context(|| format!("invalid server {url}"))?;
    // `from_shared` leaves TLS off even for `https://` URLs.
    if endpoint.uri().scheme_str() == Some("https") {
        endpoint = endpoint
            .tls_config(ClientTlsConfig::new().with_webpki_roots())
            .context("configuring TLS")?;
    }
    Ok(endpoint.connect_lazy())
}

/// Runs the OPAQUE login exchange (`StartLogin`, then `FinishLogin`) and
/// returns the session it opened, and whether its user is an admin.
async fn login(channel: Channel, username: &str, password: &str) -> Result<(Session, bool)> {
    let mut rng = OsRng;
    let start = ClientLogin::<FydeCipherSuite>::start(&mut rng, password.as_bytes())
        .map_err(|err| anyhow!("starting the OPAQUE login: {err}"))?;

    let mut users = UsersServiceClient::new(channel.clone());
    let started = users
        .start_login(proto::users::StartLoginRequest {
            username: username.to_string(),
            opaque_request: start.message.serialize().to_vec(),
        })
        .await
        .context("starting the login")?
        .into_inner();

    let credential_response = CredentialResponse::deserialize(&started.opaque_response)
        .map_err(|err| anyhow!("parsing the server's OPAQUE response: {err}"))?;
    let ksf = ksf();
    let finish = start
        .state
        .finish(
            &mut rng,
            password.as_bytes(),
            credential_response,
            ClientLoginFinishParameters::new(None, Identifiers::default(), Some(&ksf)),
        )
        .map_err(|_| anyhow!("invalid username or password"))?;

    let finished = users
        .finish_login(proto::users::FinishLoginRequest {
            login_id: started.login_id,
            opaque_upload: finish.message.serialize().to_vec(),
            device_name: DEVICE_NAME.to_string(),
            replace_session_id: String::new(),
        })
        .await
        .context("finishing the login")?
        .into_inner();

    match finished.result {
        Some(LoginResult::Succeeded(succeeded)) => {
            let authorization = format!("Bearer {}", succeeded.session_token)
                .parse()
                .context("the server returned an invalid session token")?;
            let is_admin = succeeded.role == proto::users::Role::Admin as i32;
            Ok((
                Session {
                    channel,
                    authorization,
                },
                is_admin,
            ))
        }
        Some(LoginResult::SessionLimitReached(limit)) => bail!(
            "{username} already has {} open session(s), its plan's limit: log one out before \
             publishing",
            limit.max_sessions
        ),
        None => bail!("the server's login response had no result"),
    }
}

async fn logout(session: &Session) -> Result<()> {
    UsersServiceClient::new(session.channel.clone())
        .logout(session.request(proto::users::LogoutRequest {}))
        .await?;
    Ok(())
}

/// Every script on the server, public or not, whoever owns it.
async fn list_all_scripts(session: &Session) -> Result<Vec<proto::admin::Script>> {
    let mut scripts = Vec::new();
    loop {
        let page = session
            .admin()
            .list_scripts(session.request(proto::admin::ListScriptsRequest {
                page: Some(proto::admin::Page {
                    offset: scripts.len() as u64,
                    limit: ADMIN_PAGE_SIZE,
                }),
            }))
            .await
            .context("listing scripts")?
            .into_inner();
        let fetched = page.scripts.len();
        scripts.extend(page.scripts);
        if fetched == 0 || scripts.len() as u64 >= page.total {
            return Ok(scripts);
        }
    }
}

/// Everything a script is created or updated with.
struct Draft {
    name: String,
    script: String,
    description: String,
    short_description: String,
    allowed_domains: Vec<String>,
    parameters: HashMap<String, proto::scripts::ScriptParameter>,
    /// Empty for no icon.
    icon_id: String,
}

async fn publish_scripts(session: &Session) -> Result<()> {
    let existing = list_all_scripts(session).await?;

    for scraper_name in list_scraper_names()? {
        let script_dir = PathBuf::from("scrapers").join(&scraper_name);
        let script_path = script_dir.join("script.lua");
        let script = std::fs::read_to_string(&script_path)
            .with_context(|| format!("reading Lua script {}", script_path.display()))?;
        let manifest = load_manifest(&script_dir, &scraper_name)?;
        let logo_path = script_dir.join("logo.png");
        let icon_id = if logo_path.is_file() {
            let logo = std::fs::read(&logo_path)
                .with_context(|| format!("reading logo {}", logo_path.display()))?;
            create_icon(session, logo)
                .await
                .with_context(|| format!("uploading logo {}", logo_path.display()))?
        } else {
            String::new()
        };

        let draft = Draft {
            name: manifest.name,
            script,
            description: manifest.description,
            short_description: manifest.short_description,
            allowed_domains: manifest.allowed_domains,
            parameters: manifest
                .parameters
                .into_iter()
                .map(|(key, parameter)| {
                    let parameter_type = match parameter.parameter_type {
                        ParameterType::String => proto::scripts::script_parameter::Type::String,
                        ParameterType::Number => proto::scripts::script_parameter::Type::Number,
                        ParameterType::Boolean => proto::scripts::script_parameter::Type::Boolean,
                    };
                    (
                        key,
                        proto::scripts::ScriptParameter {
                            label: parameter.label,
                            placeholder: parameter.placeholder,
                            r#type: parameter_type as i32,
                            required: parameter.required,
                            secret: parameter.secret,
                        },
                    )
                })
                .collect(),
            icon_id,
        };

        // Update the first same-named scraper this account owns; the server
        // refuses `UpdateScript` on someone else's, so move on to the next
        // candidate then, and only create a new script once none is ours.
        let mut script_id = None;
        for current in existing
            .iter()
            .filter(|s| s.name == draft.name && s.r#type == SCRAPER_TYPE)
        {
            match update_script(session, &current.id, &draft).await {
                Ok(id) => {
                    script_id = Some(id);
                    break;
                }
                Err(status) if matches!(status.code(), Code::PermissionDenied | Code::NotFound) => {
                    continue;
                }
                Err(status) => {
                    return Err(status).with_context(|| format!("updating script {scraper_name}"));
                }
            }
        }
        let (script_id, action) = match script_id {
            Some(id) => (id, "updated"),
            None => (
                create_script(session, &draft)
                    .await
                    .with_context(|| format!("creating script {scraper_name}"))?,
                "created",
            ),
        };

        // Creating or updating a script leaves it private.
        session
            .admin()
            .set_script_visibility(session.request(proto::admin::SetScriptVisibilityRequest {
                script_id,
                is_public: true,
            }))
            .await
            .with_context(|| format!("publishing script {scraper_name}"))?;
        tracing::info!("{action} and published {scraper_name}");
    }

    Ok(())
}

/// Uploads `content` as an icon, returning its id.
async fn create_icon(session: &Session, content: Vec<u8>) -> Result<String> {
    let response = session
        .icons()
        .create_icon(session.request(proto::icons::CreateIconRequest { content }))
        .await?
        .into_inner();
    let icon = response
        .icon
        .context("the server's icon response had no icon")?;
    Ok(icon.id)
}

/// Creates `draft`, returning the new script's id.
async fn create_script(session: &Session, draft: &Draft) -> Result<String> {
    // `..Default::default()` leaves `is_public` false while the protos still
    // have it (fyde-lab/server#17 removes it), so this builds against both.
    #[allow(clippy::needless_update)]
    let message = proto::scripts::CreateScriptRequest {
        name: draft.name.clone(),
        script: draft.script.clone(),
        description: draft.description.clone(),
        short_description: draft.short_description.clone(),
        allowed_domains: draft.allowed_domains.clone(),
        r#type: SCRAPER_TYPE.to_string(),
        parameters: draft.parameters.clone(),
        icon_id: draft.icon_id.clone(),
        ..Default::default()
    };
    let response = session
        .scripts()
        .create_script(session.request(message))
        .await?
        .into_inner();
    let script = response
        .script
        .context("the server's create response had no script")?;
    Ok(script.id)
}

/// Updates script `id` to `draft`, returning its id, or the server's refusal
/// as is, so the caller can tell a script this account doesn't own.
async fn update_script(
    session: &Session,
    id: &str,
    draft: &Draft,
) -> std::result::Result<String, tonic::Status> {
    // See `create_script` on `..Default::default()`.
    #[allow(clippy::needless_update)]
    let message = proto::scripts::UpdateScriptRequest {
        id: id.to_string(),
        name: draft.name.clone(),
        script: draft.script.clone(),
        description: draft.description.clone(),
        short_description: draft.short_description.clone(),
        allowed_domains: draft.allowed_domains.clone(),
        r#type: SCRAPER_TYPE.to_string(),
        parameters: draft.parameters.clone(),
        icon_id: draft.icon_id.clone(),
        ..Default::default()
    };
    session
        .scripts()
        .update_script(session.request(message))
        .await?;
    Ok(id.to_string())
}
