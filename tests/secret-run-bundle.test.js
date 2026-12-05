#!/usr/bin/env node
// qs-bitwarden-run is shipped and inspected like the other helpers, and works
// against the real vault helper: a request waits for the panel's answer,
// `read` prints the value bare, `run` masks it, a grant answers a repeat
// without a card, and `inject` writes a file only its owner can read.
//
// Needs both debug builds (the CI job makes them):
//   cargo build --manifest-path vault/Cargo.toml --locked
//   cargo build --manifest-path secret-run/Cargo.toml --locked
//
//   node tests/secret-run-bundle.test.js

const { createSuite, loadModule, repoRoot } = require("./harness")
const fs = require("fs")
const os = require("os")
const path = require("path")
const { spawn, execFileSync } = require("child_process")

const Model = loadModule()
const { check, eq, done } = createSuite("secret-run-bundle")

// --- where the panel looks ---------------------------------------------------------

eq("the bundled path is architecture-scoped",
  Model.helperBundledRelative(Model.SECRET_RUN_SPEC, "x86_64"), "bin/x86_64-linux/qs-bitwarden-run")
eq("the development path is cargo's debug output for its own package",
  Model.SECRET_RUN_DEVELOPMENT_RELATIVE, "secret-run/target/debug/qs-bitwarden-run")

// Until CI rebuilds bin/, the shipped copy may not be there yet; once it is,
// it must have its own SHA256SUMS line.
const hostDir = (Model.HELPER_ARCHITECTURES[Model.helperArchitecture(
  { x64: "x86_64", arm64: "aarch64" }[process.arch] || process.arch)] || {}).dir
const bundled = path.join(repoRoot, "bin", hostDir || "unsupported-linux", "qs-bitwarden-run")
if (fs.existsSync(bundled)) {
  const sums = fs.readFileSync(path.join(repoRoot, "bin/SHA256SUMS"), "utf8")
  check("the shipped command has its own SHA256SUMS line",
    sums.split("\n").some(l => l.endsWith(`  ${hostDir}/qs-bitwarden-run`)), sums)
}

const cli = path.join(repoRoot, Model.SECRET_RUN_DEVELOPMENT_RELATIVE)
const vault = path.join(repoRoot, "vault/target/debug/qs-bitwarden-vault")
if (!fs.existsSync(cli) || !fs.existsSync(vault)) {
  check("both helpers are built for the end-to-end checks", false,
    "build them with: cargo build --locked in vault/ and in secret-run/")
  done()
  return
}

// A root with only the debug build, so the inspection takes that one.
{
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-run-inspect-"))
  fs.mkdirSync(path.join(root, "secret-run/target/debug"), { recursive: true })
  fs.symlinkSync(cli, path.join(root, Model.SECRET_RUN_DEVELOPMENT_RELATIVE))
  const command = Model.secretRunInspectCommand(root)
  const parsed = Model.parseSecretRunInspection(execFileSync(command[0], command.slice(1)).toString())
  fs.rmSync(root, { recursive: true, force: true })
  eq("the panel's inspection accepts the built command", parsed.state + "/" + parsed.source + "/" + parsed.protocol,
    "ok/development/2")
}

// --- against the real vault helper ----------------------------------------------------

const runtime = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-run-e2e-"))
fs.chmodSync(runtime, 0o700)
const env = { PATH: process.env.PATH, XDG_RUNTIME_DIR: runtime }
const helper = spawn(vault, [], { stdio: ["pipe", "pipe", "inherit"], env })
let buffer = ""
const events = []
const waiting = []
helper.stdout.on("data", chunk => {
  buffer += chunk
  let at
  while ((at = buffer.indexOf("\n")) >= 0) {
    events.push(JSON.parse(buffer.slice(0, at)))
    buffer = buffer.slice(at + 1)
    for (const w of waiting.splice(0)) w()
  }
})
const next = match => new Promise(resolve => {
  const look = () => {
    const i = events.findIndex(match)
    if (i >= 0) resolve(events.splice(i, 1)[0])
    else waiting.push(look)
  }
  look()
})
const send = line => helper.stdin.write(line)

// The command run to its end, with the panel answering `decision` (or no
// card expected when it is null).
function cliRun(args, extraEnv, decision) {
  return new Promise(resolve => {
    const child = spawn(cli, args, { env: Object.assign({}, env, extraEnv || {}), stdio: ["ignore", "pipe", "pipe"] })
    let out = ""
    let err = ""
    let card = null
    child.stdout.on("data", d => { out += d })
    child.stderr.on("data", d => { err += d })
    if (decision) {
      next(m => m.type === "secretRequest").then(request => {
        card = request
        send(Model.secretDecisionLine(request.id, decision))
      })
    }
    child.on("close", code => resolve({ code, out, err, card }))
  })
}

const PASSWORD = "hunter22-long"
const API_KEY = "k-1234567890"

;(async () => {
  try {
    send(Model.vaultHelperLine("hello", {}))
    await next(m => m.type === "ready")
    const items = [{ id: "d1", type: 1, name: "Prod DB", login: { username: "admin", password: PASSWORD },
      fields: [{ name: "API_KEY", value: API_KEY, type: 1 }] }]
    send(Model.vaultExecLine(1, ["sh", "-c", "cat"], {}, {}, "vault", JSON.stringify({ items, sshKeys: [] })))
    await next(m => m.type === "exit" && m.id === 1)

    send(Model.secretSocketLine(true, 120))
    const opened = await next(m => m.type === "secretSocket")
    eq("the helper opens the socket where the command looks",
      opened.enabled && opened.path, path.join(runtime, "qs-bitwarden-cli", "secret-inject.sock"))

    const read = await cliRun(["read", "bw://Prod DB/password"], null, "allowOnce")
    check("read prints the approved value with no newline into a pipe", read.code === 0 && read.out === PASSWORD,
      JSON.stringify(read))
    check("and the card names the item and field, never the value",
      read.card && read.card.items[0].item === "Prod DB" && read.card.items[0].field === "password"
        && !JSON.stringify(read.card).includes(PASSWORD), JSON.stringify(read.card))

    const denied = await cliRun(["read", "bw://Prod DB/password"], null, "deny")
    check("a denial reaches the command, with nothing on stdout",
      denied.code === 1 && denied.out === "" && /denied/.test(denied.err), JSON.stringify(denied))

    const script = ["run", "--", "sh", "-c", 'printf "%s|%s\\n" "$DB_PASS" "${#DB_PASS}"']
    const ran = await cliRun(script, { DB_PASS: "bw://Prod DB/password" }, "allowWindow")
    eq("run puts the value in the environment and masks it in the output",
      ran.code === 0 && ran.out, `<concealed by qs-bitwarden>|${PASSWORD.length}\n`)
    const grants = await next(m => m.type === "secretGrants" && m.grants.length === 1)
    const again = await cliRun(script, { DB_PASS: "bw://Prod DB/password" }, null)
    check("a grant answers the same run again without a card",
      again.code === 0 && again.out === ran.out && !events.some(m => m.type === "secretRequest"), JSON.stringify(again))

    const template = path.join(runtime, "app.tmpl")
    const output = path.join(runtime, "app.env")
    fs.writeFileSync(template, "KEY={{ bw://Prod DB/custom:API_KEY }}\nUSER={{bw://Prod DB/username}}\n")
    const injected = await cliRun(["inject", "-i", template, "-o", output], null, "allowOnce")
    check("inject fills the template into a new 0600 file",
      injected.code === 0 && fs.readFileSync(output, "utf8") === `KEY=${API_KEY}\nUSER=admin\n`
        && (fs.statSync(output).mode & 0o777) === 0o600, JSON.stringify(injected))

    send(Model.secretRevokeLine(grants.grants[0].id))
    await next(m => m.type === "secretGrants" && m.grants.length === 0)
    send(Model.secretSocketLine(false, 120))
    await next(m => m.type === "secretSocket" && m.enabled === false)
    check("closing the socket removes it", !fs.existsSync(opened.path), opened.path)
  } catch (e) {
    check("the end-to-end run completes", false, e && e.stack)
  } finally {
    helper.stdin.end()
    helper.kill()
    fs.rmSync(runtime, { recursive: true, force: true })
    done()
  }
})()

setTimeout(() => {
  check("the end-to-end run finishes in time", false, "timed out; events: " + JSON.stringify(events))
  helper.kill()
  done()
  process.exit(1)
}, 60000).unref()

