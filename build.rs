//! Compiles the client side of the fyde server's gRPC APIs that `publish`
//! calls directly (see `src/publish.rs`): users (login), icons, scripts and
//! admin. Mirrors `../sdk/build.rs`: the protos come from the Buf Schema
//! Registry's `buf.build/fyde-lab/api` module (published from
//! `../server/protos`), or from a local checkout given as `FYDE_PROTO_DIR`.

use std::path::{Path, PathBuf};
use std::process::Command;

const BUF_MODULE: &str = "buf.build/fyde-lab/api";
const PROTO_DIR_ENV: &str = "FYDE_PROTO_DIR";
const PROTOS: [&str; 4] = [
    "users/v1/users.proto",
    "icons/v1/icons.proto",
    "scripts/v1/scripts.proto",
    "admin/v1/admin.proto",
];

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let proto_dir = match std::env::var_os(PROTO_DIR_ENV) {
        Some(dir) => {
            let dir = PathBuf::from(dir);
            println!("cargo:rerun-if-env-changed={PROTO_DIR_ENV}");
            println!("cargo:rerun-if-changed={}", dir.display());
            dir
        }
        // No rerun-if directive on this path, so cargo always reruns this
        // script and never compiles against a stale export of the module.
        None => export_from_bsr()?,
    };

    let protos: Vec<PathBuf> = PROTOS.iter().map(|proto| proto_dir.join(proto)).collect();
    tonic_prost_build::configure()
        .build_server(false)
        .compile_protos(&protos, &[proto_dir])?;

    Ok(())
}

/// Exports [`BUF_MODULE`] into `OUT_DIR` with `buf` and returns where it went.
fn export_from_bsr() -> Result<PathBuf, Box<dyn std::error::Error>> {
    let out_dir = std::env::var("OUT_DIR")?;
    let proto_dir = Path::new(&out_dir).join("api-protos");

    let status = Command::new("buf")
        .args(["export", BUF_MODULE, "-o"])
        .arg(&proto_dir)
        .status()
        .map_err(|err| format!("failed to run buf (or set {PROTO_DIR_ENV}): {err}"))?;
    if !status.success() {
        return Err(format!("buf export {BUF_MODULE} failed with status {status}").into());
    }

    Ok(proto_dir)
}
