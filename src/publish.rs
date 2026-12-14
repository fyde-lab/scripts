//! The `publish` command: uploads scrapers under `scrapers/` to the script
//! store (fyde-lab/store), the source of truth for the scripts fyde servers
//! serve. Each scraper folder goes as is (`manifest.json`, `script.lua` and
//! `logo.png` when there is one) to the store's `POST /api/v1/publish`,
//! authenticated by one of the store account's API tokens. The store makes
//! it a new version of that account's script with the manifest's `name` (or
//! a new script), pending an admin's review, and adds nothing when the
//! latest version already holds the same content.

use std::path::Path;
use std::time::Duration;

use anyhow::{Context, Result, bail};
use reqwest::multipart::{Form, Part};
use serde::Deserialize;

use crate::PublishArgs;

/// The environment variable `publish` reads the store API token from, unless
/// `--token-stdin` is given.
const TOKEN_ENV: &str = "FYDE_STORE_TOKEN";

/// The `type` every script `publish` uploads has.
const SCRIPT_TYPE: &str = "scraper";

/// How long one upload may take, response included.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(60);

/// The store's answer to an upload (`web/api.rs`'s `PublishResponse`).
#[derive(Deserialize)]
struct Published {
    /// The script's id in the store.
    id: String,
    /// The script's latest version: the one just added, or the unchanged
    /// latest.
    version: u64,
    /// That version's review status (`pending`, `approved` or `rejected`).
    status: String,
    /// Whether a version was added.
    changed: bool,
    /// The script's page on the store.
    url: String,
}

/// The store's error body.
#[derive(Deserialize)]
struct StoreError {
    error: String,
}

/// Uploads every scraper named in `args` (every one under `scrapers/` when
/// none is), in order. A scraper the store refuses doesn't stop the others:
/// the command fails at the end, naming each one that wasn't published.
pub async fn publish(args: PublishArgs) -> Result<()> {
    let token = token(&args)?;
    let endpoint = endpoint(&args.store)?;

    // `reqwest` is built without a default crypto provider: rustls stays on
    // `ring`, the one `tonic` already uses here.
    let _ = rustls::crypto::ring::default_provider().install_default();
    let client = reqwest::Client::builder()
        .timeout(REQUEST_TIMEOUT)
        .build()
        .context("building the HTTP client")?;

    let names = if args.scrapers.is_empty() {
        crate::list_scraper_names()?
    } else {
        args.scrapers
    };

    let mut failed = Vec::new();
    for name in &names {
        if let Err(err) = publish_one(&client, &endpoint, &token, name).await {
            tracing::error!("{name}: {err:#}");
            failed.push(name.as_str());
        }
    }
    if !failed.is_empty() {
        bail!("not published: {}", failed.join(", "));
    }
    Ok(())
}

/// Uploads `scrapers/<name>` and logs what the store made of it.
async fn publish_one(
    client: &reqwest::Client,
    endpoint: &reqwest::Url,
    token: &str,
    name: &str,
) -> Result<()> {
    let dir = Path::new("scrapers").join(name);
    // Catches a malformed manifest here, with the same message `check`
    // gives, rather than as the store's refusal.
    crate::load_manifest(&dir, name)?;

    let manifest = read(&dir.join("manifest.json"))?;
    let script = read(&dir.join("script.lua"))?;
    let mut form = Form::new()
        .text("type", SCRIPT_TYPE)
        .part(
            "manifest",
            file(manifest, "manifest.json", "application/json")?,
        )
        .part("script", file(script, "script.lua", "text/plain")?);
    let logo = dir.join("logo.png");
    if logo.is_file() {
        form = form.part("icon", file(read(&logo)?, "logo.png", "image/png")?);
    }

    let response = client
        .post(endpoint.clone())
        .bearer_auth(token)
        .multipart(form)
        .send()
        .await
        .with_context(|| format!("sending {name} to {endpoint}"))?;
    let status = response.status();
    if !status.is_success() {
        let body = response.text().await.unwrap_or_default();
        let reason = serde_json::from_str::<StoreError>(&body)
            .map(|error| error.error)
            .unwrap_or(body);
        match status {
            reqwest::StatusCode::UNAUTHORIZED => {
                bail!("the store refused the API token ({reason}): create one under /my/tokens")
            }
            _ => bail!("the store answered {status}: {reason}"),
        }
    }
    let published: Published = response
        .json()
        .await
        .context("reading the store's answer")?;

    let Published {
        id,
        version,
        status,
        changed,
        url,
    } = published;
    if !changed {
        tracing::info!(%id, "{name} is unchanged: version {version} is {status} ({url})");
    } else if version == 1 {
        tracing::info!(%id, "{name} created: version 1 is {status} ({url})");
    } else {
        tracing::info!(%id, "{name} updated: version {version} is {status} ({url})");
    }
    Ok(())
}

/// The store API token: the first line of stdin with `--token-stdin`, else
/// [`TOKEN_ENV`]. Never a flag, which would show in the process list.
fn token(args: &PublishArgs) -> Result<String> {
    let token = if args.token_stdin {
        let mut line = String::new();
        std::io::stdin()
            .read_line(&mut line)
            .context("reading the store API token from stdin")?;
        line.trim().to_owned()
    } else {
        std::env::var(TOKEN_ENV)
            .map(|token| token.trim().to_owned())
            .unwrap_or_default()
    };
    if token.is_empty() {
        bail!(
            "no store API token: set {TOKEN_ENV} or pass one on stdin with --token-stdin \
             (create one on the store under /my/tokens)"
        );
    }
    Ok(token)
}

/// `<store>/api/v1/publish`, keeping any path the store is served under.
fn endpoint(store: &str) -> Result<reqwest::Url> {
    let mut base =
        reqwest::Url::parse(store).with_context(|| format!("invalid store URL {store:?}"))?;
    if !matches!(base.scheme(), "http" | "https") {
        bail!("invalid store URL {store:?}: expected http or https");
    }
    if !base.path().ends_with('/') {
        let path = format!("{}/", base.path());
        base.set_path(&path);
    }
    base.join("api/v1/publish")
        .with_context(|| format!("invalid store URL {store:?}"))
}

fn read(path: &Path) -> Result<Vec<u8>> {
    std::fs::read(path).with_context(|| format!("reading {}", path.display()))
}

fn file(bytes: Vec<u8>, file_name: &'static str, mime: &str) -> Result<Part> {
    Part::bytes(bytes)
        .file_name(file_name)
        .mime_str(mime)
        .context("building the upload")
}

#[cfg(test)]
mod tests {
    use super::endpoint;

    #[test]
    fn endpoint_keeps_the_stores_path() {
        let url = |store| endpoint(store).map(|url| url.to_string()).ok();
        assert_eq!(
            url("https://store.example").as_deref(),
            Some("https://store.example/api/v1/publish")
        );
        assert_eq!(
            url("http://127.0.0.1:40060/").as_deref(),
            Some("http://127.0.0.1:40060/api/v1/publish")
        );
        assert_eq!(
            url("https://example.org/store").as_deref(),
            Some("https://example.org/store/api/v1/publish")
        );
        assert_eq!(url("ftp://example.org"), None);
        assert_eq!(url("not a url"), None);
    }
}
