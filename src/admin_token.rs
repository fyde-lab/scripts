//! The `admin-token` command: logs into a fyde server as an admin (OPAQUE,
//! over `users.v1`, called directly over gRPC rather than through
//! `fyde-sdk`'s `Client`) and prints the admin session's token, for clients
//! that authenticate with it as a bearer token (e.g. the server's admin MCP).

use anyhow::{Context, Result, anyhow, bail};
use argon2::{Algorithm, Argon2, Params, Version};
use opaque_ke::ciphersuite::CipherSuite;
use opaque_ke::rand::RngCore as _;
use opaque_ke::rand::rngs::OsRng;
use opaque_ke::{ClientLogin, ClientLoginFinishParameters, CredentialResponse};
use sha2::Digest as _;
use tonic::Code;
use tonic::transport::{Channel, ClientTlsConfig, Endpoint};

use crate::LoginArgs;

mod proto {
    pub mod users {
        tonic::include_proto!("users.v1");
    }
}

use proto::users::users_service_client::UsersServiceClient;
use proto::users::{FinishLoginRequest, StartLoginRequest, finish_login_response};

/// The name the session `admin-token` opens shows under in the account's
/// session list, to find it again to revoke it.
const ADMIN_TOKEN_DEVICE_NAME: &str = "fyde-scripts-admin-token";

/// The OPAQUE ciphersuite of the fyde protocol: ristretto255 for the OPRF and
/// the key exchange, SHA-512 as the key-exchange hash (3DH), Argon2id as the
/// key-stretching function. Must match `fyde-sdk`'s (`users/crypto.rs`) and
/// the server's, or the login can't succeed.
struct FydeCipherSuite;

impl CipherSuite for FydeCipherSuite {
    type OprfCs = opaque_ke::Ristretto255;
    type KeyExchange = opaque_ke::TripleDh<opaque_ke::Ristretto255, sha2::Sha512>;
    type Ksf = Argon2<'static>;
}

/// Argon2id with `fyde-sdk`'s parameters (64 MiB, 3 iterations, 4 lanes):
/// the account's record was registered with these, so a login must stretch
/// the password exactly the same way.
fn ksf() -> Argon2<'static> {
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(64 * 1024, 3, 4, None).expect("hardcoded Argon2 parameters are valid"),
    )
}

/// The admin password: `--password`, or the first line of stdin (without its
/// line ending) with `--password-stdin`. clap guarantees exactly one is set.
fn password(args: &LoginArgs) -> Result<String> {
    if let Some(password) = &args.password {
        return Ok(password.clone());
    }
    let mut line = String::new();
    std::io::stdin()
        .read_line(&mut line)
        .context("reading the password from stdin")?;
    let password = line.trim_end_matches(['\n', '\r']);
    if password.is_empty() {
        bail!("--password-stdin: no password on stdin");
    }
    Ok(password.to_owned())
}

/// Logs into `args.server` as `args.username`, opening an admin session, and
/// prints its token alone on stdout (so `$(cargo run -q -- admin-token ...)`
/// captures just the token). It doesn't log out: the token is the point, and it stays valid until the session is revoked.
pub async fn admin_token(args: LoginArgs) -> Result<()> {
    let password = password(&args)?;
    let channel = connect(&args.server).await?;

    let token = login(
        &mut UsersServiceClient::new(channel),
        &args.username,
        &password,
        ADMIN_TOKEN_DEVICE_NAME,
    )
    .await
    .with_context(|| format!("logging in as {}", args.username))?;

    println!("{token}");
    Ok(())
}

async fn connect(url: &str) -> Result<Channel> {
    let mut endpoint =
        Endpoint::from_shared(url.to_string()).with_context(|| format!("invalid URL {url}"))?;
    if url.starts_with("https://") {
        endpoint = endpoint
            .tls_config(ClientTlsConfig::new().with_webpki_roots())
            .context("configuring TLS")?;
    }
    endpoint
        .connect()
        .await
        .with_context(|| format!("connecting to {url}"))
}

/// Runs the OPAQUE login exchange, opening an admin session listed as
/// `device_name`, and returns its token. The password never leaves this
/// process.
async fn login(
    users: &mut UsersServiceClient<Channel>,
    username: &str,
    password: &str,
    device_name: &str,
) -> Result<String> {
    let start = ClientLogin::<FydeCipherSuite>::start(&mut OsRng, password.as_bytes())
        .map_err(|err| anyhow!("failed to start the OPAQUE login: {err}"))?;
    let started = users
        .start_login(StartLoginRequest {
            username: username.to_string(),
            opaque_request: start.message.serialize().to_vec(),
        })
        .await
        .context("starting the login")?
        .into_inner();

    let response = CredentialResponse::<FydeCipherSuite>::deserialize(&started.opaque_response)
        .map_err(|err| anyhow!("the server sent a malformed login response: {err}"))?;
    let ksf = ksf();
    let finished = start.state.finish(
        &mut OsRng,
        password.as_bytes(),
        response,
        ClientLoginFinishParameters::new(None, Default::default(), Some(&ksf)),
    );

    // A wrong password usually fails right here. The server's pending
    // exchange is single-use: close it with a finalization that can't
    // verify (a random MAC), as fyde-sdk does, rather than leave it behind.
    let (opaque_upload, rejected_locally) = match finished {
        Ok(result) => (result.message.serialize().to_vec(), false),
        Err(_) => {
            let mut mac = vec![0u8; sha2::Sha512::output_size()];
            OsRng.fill_bytes(&mut mac);
            (mac, true)
        }
    };

    let finished = users
        .finish_login(FinishLoginRequest {
            login_id: started.login_id,
            opaque_upload,
            device_name: device_name.to_string(),
            replace_session_id: String::new(),
            // The token is for admin-only endpoints, so open an admin session: it
            // doesn't count toward the plan's session limit, so logging in
            // never needs another device logged out first.
            admin_session: true,
        })
        .await;
    if rejected_locally {
        bail!("invalid username or password");
    }
    let finished = match finished {
        Ok(response) => response.into_inner(),
        Err(status) if status.code() == Code::Unauthenticated => {
            bail!("invalid username or password")
        }
        Err(status) if status.code() == Code::PermissionDenied => {
            bail!("only an admin account may open an admin session")
        }
        Err(status) => return Err(status).context("finishing the login"),
    };

    match finished.result {
        Some(finish_login_response::Result::Succeeded(succeeded)) => Ok(succeeded.session_token),
        Some(finish_login_response::Result::SessionLimitReached(limit)) => bail!(
            "the account already has {} open session(s), its plan's limit: log one out first",
            limit.max_sessions
        ),
        None => bail!("the server's login response carries no result"),
    }
}
