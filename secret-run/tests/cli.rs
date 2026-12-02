//! The real binary against a stand-in for the vault helper's secret socket
//! that approves at once: the protocol, injection, masking and the refusals.
//! tests/secret-run-bundle.test.js runs it against the real helper.

use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::thread::JoinHandle;

const BIN: &str = env!("CARGO_BIN_EXE_qs-bitwarden-run");

fn temp_dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("qsbw-run-test-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn mode(path: &Path, mode: u32) {
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
}

/// Answers one request with `values`, as the helper does once the card is
/// approved, and hands back the request it was sent.
fn serve(runtime: &Path, values: &[&str]) -> JoinHandle<Value> {
    let dir = runtime.join("qs-bitwarden-cli");
    std::fs::create_dir_all(&dir).unwrap();
    mode(&dir, 0o700);
    let path = dir.join("secret-inject.sock");
    let listener = UnixListener::bind(&path).unwrap();
    mode(&path, 0o600);
    let hex: Vec<String> = values
        .iter()
        .map(|value| value.bytes().map(|b| format!("{b:02x}")).collect())
        .collect();
    std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut reader = BufReader::new(stream.try_clone().unwrap());
        let mut line = String::new();
        reader.read_line(&mut line).unwrap();
        let request: Value = serde_json::from_str(&line).unwrap();
        writeln!(&stream, r#"{{"v":1,"type":"approved"}}"#).unwrap();
        line.clear();
        reader.read_line(&mut line).unwrap();
        assert_eq!(line.trim(), r#"{"v":1,"type":"ready"}"#);
        writeln!(
            &stream,
            "{}",
            json!({"v": 1, "type": "resolved", "values": hex})
        )
        .unwrap();
        request
    })
}

fn cli(runtime: &Path, args: &[&str], env: &[(&str, &str)]) -> Output {
    Command::new(BIN)
        .args(args)
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap_or_default())
        .env("XDG_RUNTIME_DIR", runtime)
        .envs(env.iter().copied())
        .stdin(Stdio::null())
        .output()
        .unwrap()
}

#[test]
fn version_and_self_test() {
    let version = Command::new(BIN).arg("--version").output().unwrap();
    assert_eq!(
        String::from_utf8(version.stdout).unwrap(),
        format!(
            "qs-bitwarden-run {} (protocol 1)\n",
            env!("CARGO_PKG_VERSION")
        )
    );
    let test = Command::new(BIN).arg("--self-test").output().unwrap();
    assert!(
        test.status.success(),
        "{}",
        String::from_utf8_lossy(&test.stderr)
    );
}

#[test]
fn run_injects_masks_and_passes_the_exit_code_on() {
    let runtime = temp_dir("run");
    let server = serve(&runtime, &["hunter22"]);
    let out = cli(
        &runtime,
        &[
            "run",
            "--",
            "sh",
            "-c",
            "printf 'pw=%s len=%s\\n' \"$DB_PASS\" \"${#DB_PASS}\"; exit 3",
        ],
        &[("DB_PASS", "bw://Prod DB/password"), ("PLAIN", "bw:/not")],
    );
    let request = server.join().unwrap();
    assert_eq!(
        out.status.code(),
        Some(3),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert_eq!(
        String::from_utf8(out.stdout).unwrap(),
        "pw=<concealed by qs-bitwarden> len=8\n"
    );
    assert_eq!(request["mode"], "run");
    assert_eq!(
        request["refs"],
        json!([{"item": "Prod DB", "field": "password"}])
    );
    let sh = std::fs::canonicalize(
        std::env::split_paths(&std::env::var_os("PATH").unwrap())
            .map(|dir| dir.join("sh"))
            .find(|path| path.exists())
            .unwrap(),
    )
    .unwrap();
    assert_eq!(request["command"], sh.to_str().unwrap());
    let _ = std::fs::remove_dir_all(&runtime);
}

#[test]
fn inject_writes_a_file_only_its_owner_can_read() {
    let runtime = temp_dir("inject");
    let server = serve(&runtime, &["me", "s3cret"]);
    let template = runtime.join("app.tmpl");
    let output = runtime.join("app.conf");
    std::fs::write(
        &template,
        "user={{ bw://DB/username }}\npass={{bw://DB/password}}\n{{ keep }}\n",
    )
    .unwrap();
    let out = cli(
        &runtime,
        &[
            "inject",
            "-i",
            template.to_str().unwrap(),
            "-o",
            output.to_str().unwrap(),
        ],
        &[],
    );
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert_eq!(server.join().unwrap()["command"], Value::Null);
    assert_eq!(
        std::fs::read_to_string(&output).unwrap(),
        "user=me\npass=s3cret\n{{ keep }}\n"
    );
    assert_eq!(
        std::fs::metadata(&output).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let _ = std::fs::remove_dir_all(&runtime);
}

#[test]
fn a_socket_directory_others_can_reach_is_refused() {
    let runtime = temp_dir("refuse");
    let _server = serve(&runtime, &["hunter22"]);
    mode(&runtime.join("qs-bitwarden-cli"), 0o755);
    let out = cli(&runtime, &["read", "bw://DB/password"], &[]);
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    assert!(String::from_utf8_lossy(&out.stderr).contains("not a private directory"));
    let _ = std::fs::remove_dir_all(&runtime);
}
