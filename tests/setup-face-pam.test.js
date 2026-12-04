#!/usr/bin/env node
// scripts/setup-face-pam.sh: CLI validation on the unmodified script, plus
// end-to-end filesystem scenarios in a temp sandbox with fake sudo/chown
// (and fake stat only where testing root uid 0 parity).
//
//   node tests/setup-face-pam.test.js

const fs = require("fs")
const os = require("os")
const path = require("path")
const { spawnSync } = require("child_process")
const { createSuite, read, repoRoot } = require("./harness")

const { check, eq, done } = createSuite("setup-face-pam")

const realScriptPath = path.join(repoRoot, "scripts/setup-face-pam.sh")
const realScript = read("scripts/setup-face-pam.sh")

const PAM_DIR_LINE = "pam_dir=/etc/pam.d"
const MODULE_DIRS_LINE = "module_dirs=(/usr/lib/security /lib/security)"
const HOWDY_CONFIG_LINE = "howdy_config=/etc/howdy/config.ini"

function resolveBin(name) {
  const r = spawnSync("bash", ["-c", `command -v ${name}`], { encoding: "utf8" })
  return (r.stdout || "").trim() || `/usr/bin/${name}`
}

const REAL_STAT = resolveBin("stat")
const REAL_MKTEMP = resolveBin("mktemp")
const REAL_MKFIFO = resolveBin("mkfifo")

const sq = s => "'" + String(s).replace(/'/g, "'\\''") + "'"

const expectedContent = mod => [
  "#%PAM-1.0",
  "# Written by qs-bitwarden-cli's scripts/setup-face-pam.sh. Used only by the",
  "# Bitwarden panel's face unlock; remove with that script's --remove.",
  `auth       [success=done ignore=bad default=die] ${mod}`,
  "auth       required    pam_deny.so",
  "account    required    pam_permit.so",
  "password   required    pam_deny.so",
  "session    required    pam_deny.so",
  ""
].join("\n")

function readSudoCalls(sudoLog) {
  if (!fs.existsSync(sudoLog)) return []
  const count = fs.readFileSync(sudoLog, "utf8").split("\n").filter(Boolean).length
  const calls = []
  for (let i = 1; i <= count; i++) {
    const raw = fs.readFileSync(`${sudoLog}.argv.${i}`)
    const parts = raw.toString("utf8").split("\0")
    if (parts.length && parts[parts.length - 1] === "") parts.pop()
    calls.push(parts)
  }
  return calls
}

function clearLogs(sudoLog, chownLog, mktempLog) {
  const dir = path.dirname(sudoLog)
  const base = path.basename(sudoLog)
  for (const name of fs.readdirSync(dir)) {
    if (name === base || name.startsWith(base + ".argv.")) {
      fs.rmSync(path.join(dir, name), { force: true })
    }
  }
  fs.rmSync(chownLog, { force: true })
  fs.rmSync(mktempLog, { force: true })
}

function readLines(file) {
  if (!fs.existsSync(file)) return []
  return fs.readFileSync(file, "utf8").split("\n").filter(Boolean)
}

function restoreWritable(root) {
  if (!fs.existsSync(root)) return
  const walk = p => {
    let st
    try { st = fs.lstatSync(p) } catch (e) { return }
    if (st.isSymbolicLink()) return
    if (st.isDirectory()) {
      try { fs.chmodSync(p, 0o755) } catch (e) {}
      for (const name of fs.readdirSync(p)) walk(path.join(p, name))
    } else if (st.isFile()) {
      try { fs.chmodSync(p, 0o644) } catch (e) {}
    }
  }
  walk(root)
}

function withSandbox(fn) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-face-pam-"))
  try {
    const pamDir = path.join(root, "pam.d")
    const modDir1 = path.join(root, "usr-lib-security")
    const modDir2 = path.join(root, "lib-security")
    const binDir = path.join(root, "bin")
    const statBinDir = path.join(root, "stat-bin")
    const logDir = path.join(root, "logs")
    for (const d of [pamDir, modDir1, modDir2, binDir, statBinDir, logDir]) {
      fs.mkdirSync(d, { mode: 0o755 })
    }
    fs.chmodSync(pamDir, 0o755)

    const howdyConfig = path.join(root, "howdy-config.ini")
    const sudoLog = path.join(logDir, "sudo.log")
    const chownLog = path.join(logDir, "chown.log")
    const mktempLog = path.join(logDir, "mktemp.log")

    fs.writeFileSync(path.join(binDir, "sudo"), [
      "#!/bin/bash",
      'printf "CALL\\n" >> "$QSBW_SUDO_LOG"',
      'n="$(wc -l < "$QSBW_SUDO_LOG")"',
      'printf "%s\\0" "$@" > "${QSBW_SUDO_LOG}.argv.${n}"',
      'exec "$@"'
    ].join("\n") + "\n", { mode: 0o755 })

    fs.writeFileSync(path.join(binDir, "chown"), [
      "#!/bin/bash",
      'printf "%s\\n" "$*" >> "$QSBW_CHOWN_LOG"',
      "exit 0"
    ].join("\n") + "\n", { mode: 0o755 })

    fs.writeFileSync(path.join(binDir, "mktemp"), [
      "#!/bin/bash",
      `out="$(${sq(REAL_MKTEMP)} "$@")" || exit $?`,
      'printf "%s\\n" "$out" >> "$QSBW_MKTEMP_LOG"',
      'printf "%s\\n" "$out"'
    ].join("\n") + "\n", { mode: 0o755 })

    // Thin stat shim: lets the pam_dir ownership check see uid 0 when the
    // test does not run as root.
    fs.writeFileSync(path.join(statBinDir, "stat"), [
      "#!/bin/bash",
      "follow=()",
      'fmt=""',
      'while [ "$#" -gt 0 ]; do',
      '  case "$1" in',
      '    -L) follow+=(-L); shift ;;',
      '    -c) fmt="$2"; shift 2 ;;',
      '    --) shift; break ;;',
      '    *) break ;;',
      "  esac",
      "done",
      'target="$1"',
      'case "$fmt" in',
      "  '%f:%u:%a')",
      `    out="$(${sq(REAL_STAT)} "\${follow[@]}" -c '%f:%u:%a' -- "$target")" || exit $?`,
      '    IFS=":" read -r f u a <<< "$out"',
      '    [ -n "${QSBW_FAKE_DIR_UID:-}" ] && u="$QSBW_FAKE_DIR_UID"',
      '    printf "%s:%s:%s\\n" "$f" "$u" "$a"',
      "    ;;",
      "  *)",
      `    exec ${sq(REAL_STAT)} "\${follow[@]}" -c "$fmt" -- "$target"`,
      "    ;;",
      "esac"
    ].join("\n") + "\n", { mode: 0o755 })

    const patchedScript = realScript
      .split("\n")
      .map(line => {
        if (line === PAM_DIR_LINE) return `pam_dir=${sq(pamDir)}`
        if (line === MODULE_DIRS_LINE) return `module_dirs=(${sq(modDir1)} ${sq(modDir2)})`
        if (line === HOWDY_CONFIG_LINE) return `howdy_config=${sq(howdyConfig)}`
        return line
      })
      .join("\n")
    for (const original of [PAM_DIR_LINE, MODULE_DIRS_LINE, HOWDY_CONFIG_LINE]) {
      if (patchedScript.split("\n").includes(original)) {
        throw new Error(`sandbox substitution did not apply (${original}); the test would touch /etc`)
      }
    }
    const scriptPath = path.join(root, "setup-face-pam.sh")
    fs.writeFileSync(scriptPath, patchedScript, { mode: 0o755 })

    const serviceFile = path.join(pamDir, "qs-bitwarden-face")

    const run = (args = [], opts = {}) => {
      clearLogs(sudoLog, chownLog, mktempLog)
      const useStatShim = opts.fakeDirUid !== undefined
      const pathParts = []
      if (useStatShim) pathParts.push(statBinDir)
      pathParts.push(binDir, "/usr/bin", "/bin")
      const env = {
        PATH: pathParts.join(":"),
        LC_ALL: "C",
        QSBW_SUDO_LOG: sudoLog,
        QSBW_CHOWN_LOG: chownLog,
        QSBW_MKTEMP_LOG: mktempLog
      }
      if (opts.fakeDirUid !== undefined) env.QSBW_FAKE_DIR_UID = String(opts.fakeDirUid)
      const res = spawnSync(opts.script || scriptPath, args, {
        encoding: "utf8",
        input: opts.input !== undefined ? opts.input : "",
        timeout: opts.timeout || 5000,
        env
      })
      return {
        status: res.status,
        signal: res.signal,
        stdout: res.stdout || "",
        stderr: res.stderr || "",
        sudoCalls: readSudoCalls(sudoLog),
        chownCalls: readLines(chownLog),
        mktempCalls: readLines(mktempLog),
        env
      }
    }

    const installModule = (name, dir = modDir1) => {
      const p = path.join(dir, name)
      fs.writeFileSync(p, "fake-pam-module\n", { mode: 0o644 })
      return p
    }

    return fn({ patchedScript, howdyConfig, root, pamDir, modDir1, modDir2, serviceFile, run, installModule, scriptPath })
  } finally {
    restoreWritable(root)
    fs.rmSync(root, { recursive: true, force: true })
  }
}

// -------------------------------------------------------------------------
// Unmodified script checks and CLI parsing
// -------------------------------------------------------------------------

check("script is executable", (fs.statSync(realScriptPath).mode & 0o111) !== 0,
  "chmod +x scripts/setup-face-pam.sh")
eq("bash -n accepts the unmodified script",
  spawnSync("bash", ["-n", realScriptPath], { encoding: "utf8" }).status, 0)

const scriptLines = realScript.split("\n")
eq("literal pam_dir assignment appears once",
  scriptLines.filter(l => l === PAM_DIR_LINE).length, 1)
eq("literal module_dirs assignment appears once",
  scriptLines.filter(l => l === MODULE_DIRS_LINE).length, 1)

withSandbox(({ patchedScript, root, pamDir, modDir1, modDir2, run }) => {
  check("sandbox rewrites pam_dir and module_dirs",
    patchedScript !== realScript
      && patchedScript.includes(`pam_dir=${sq(pamDir)}`)
      && patchedScript.includes(`module_dirs=(${sq(modDir1)} ${sq(modDir2)})`)
      && !patchedScript.includes(PAM_DIR_LINE) && !patchedScript.includes(MODULE_DIRS_LINE)
      && pamDir.startsWith(root),
    "sandbox substitution did not apply; the test would touch /etc")

  const help = run(["--help"], { script: realScriptPath })
  eq("--help exits 0", help.status, 0)
  check("--help prints usage with --module and --remove",
    help.stdout.includes("--module") && help.stdout.includes("--remove")
      && help.stdout.includes("/etc/pam.d/qs-bitwarden-face"), help.stdout)

  for (const [label, args] of [
    ["unknown flag", ["--no-such-flag"]],
    ["--remove extra", ["--remove", "extra"]],
    ["--module bogus", ["--module", "bogus"]],
    ["--module=glance", ["--module=glance"]],
    ["--module without arg", ["--module"]],
    ["--module glance extra", ["--module", "glance", "extra"]]
  ]) {
    const r = run(args, { script: realScriptPath })
    check(`${label} exits non-zero`, r.status !== 0 && r.status !== null,
      `status=${r.status} stderr=${JSON.stringify(r.stderr)}`)
    eq(`${label} makes zero sudo calls`, r.sudoCalls.length, 0)
  }
})

// -------------------------------------------------------------------------
// Parent directory safety and module discovery
// -------------------------------------------------------------------------

withSandbox(({ pamDir, run, installModule }) => {
  installModule("pam_glance.so")
  const nonRoot = run([], process.getuid() === 0 ? { fakeDirUid: 1000 } : {})
  check("non-root pam_dir is refused", nonRoot.status !== 0 && /owned by root/.test(nonRoot.stderr),
    `status=${nonRoot.status} stderr=${nonRoot.stderr}`)
  eq("non-root pam_dir makes zero sudo calls", nonRoot.sudoCalls.length, 0)

  fs.chmodSync(pamDir, 0o775)
  const groupWritable = run([], { fakeDirUid: 0 })
  fs.chmodSync(pamDir, 0o755)
  check("group-writable pam_dir is refused",
    groupWritable.status !== 0 && /writable only by root/.test(groupWritable.stderr),
    `status=${groupWritable.status} stderr=${groupWritable.stderr}`)
  eq("group-writable pam_dir makes zero sudo calls", groupWritable.sudoCalls.length, 0)
})

withSandbox(({ modDir1, run, installModule }) => {
  const missing = run([], { fakeDirUid: 0 })
  check("missing modules exits non-zero and explains howdy v3 / pam_python.so",
    missing.status !== 0 && /howdy v3/i.test(missing.stderr) && missing.stderr.includes("pam_python.so"),
    missing.stderr)
  eq("missing modules makes zero sudo calls", missing.sudoCalls.length, 0)

  // Broken symlink must not count as an installed module.
  fs.symlinkSync("/nonexistent/qsbw/pam_glance.so", path.join(modDir1, "pam_glance.so"))
  const broken = run([], { fakeDirUid: 0 })
  check("broken module symlink is rejected", broken.status !== 0, `status=${broken.status}`)
  fs.unlinkSync(path.join(modDir1, "pam_glance.so"))

  installModule("pam_glance.so")
  const wrongReq = run(["--module", "howdy"], { fakeDirUid: 0 })
  check("missing requested module exits non-zero",
    wrongReq.status !== 0 && /howdy v3/i.test(wrongReq.stderr), wrongReq.stderr)
  eq("missing requested module makes zero sudo calls", wrongReq.sudoCalls.length, 0)
})

// -------------------------------------------------------------------------
// Preview, confirmation, atomic install, and root-side checks
// -------------------------------------------------------------------------

withSandbox(({ pamDir, serviceFile, run, installModule }) => {
  installModule("pam_glance.so")
  const want = expectedContent("pam_glance.so")

  for (const [label, input] of [["declining with n", "n\n"], ["empty EOF", ""]]) {
    const r = run([], { fakeDirUid: 0, input })
    eq(`${label} exits 0`, r.status, 0)
    check(`${label} prints the exact PAM content`, r.stdout.includes(want.trimEnd()), r.stdout)
    check(`${label} reports nothing changed`, r.stdout.includes("nothing changed."), r.stdout)
    eq(`${label} makes zero sudo calls`, r.sudoCalls.length, 0)
    check(`${label} creates no file`, !fs.existsSync(serviceFile), "file was created")
  }

  let capturedSnippet = ""
  let capturedArgs = []
  for (const [label, input] of [["y", "y\n"], ["padded YES", "  YES  \n"], ["y without newline", "y"]]) {
    fs.rmSync(serviceFile, { force: true })
    const r = run([], { fakeDirUid: 0, input })
    eq(`accepting (${label}) exits 0`, r.status, 0)
    eq(`accepting (${label}) invokes sudo once`, r.sudoCalls.length, 1)
    const tmpPath = r.mktempCalls[0] || ""
    check(`accepting (${label}) stages temp file inside pam_dir`,
      r.mktempCalls.length === 1 && path.dirname(tmpPath) === pamDir
        && path.basename(tmpPath).startsWith(".qs-bitwarden-face."),
      `tmpPath=${tmpPath} pamDir=${pamDir}`)
    eq(`accepting (${label}) leaves no temp files behind`,
      fs.readdirSync(pamDir).join(","), "qs-bitwarden-face")
    check(`accepting (${label}) chowns temp file to 0:0`,
      r.chownCalls.length === 1 && r.chownCalls[0] === `0:0 -- ${tmpPath}`,
      JSON.stringify(r.chownCalls))
    eq(`accepting (${label}) writes exact PAM bytes`, fs.readFileSync(serviceFile, "utf8"), want)
    eq(`accepting (${label}) writes mode 0644`, fs.lstatSync(serviceFile).mode & 0o7777, 0o644)
    if (!capturedSnippet && r.sudoCalls[0]) {
      capturedSnippet = r.sudoCalls[0][2]
      capturedArgs = r.sudoCalls[0].slice(4)
    }
  }
  check("root side receives the previewed content as its fourth argument",
    capturedArgs[3] === want.trimEnd(), JSON.stringify(capturedArgs))

  // Runtime test of the extracted root-side snippet.
  fs.rmSync(serviceFile, { force: true })
  const env = run([], { fakeDirUid: 0, input: "n\n" }).env
  const good = want.trimEnd()
  const runSnippet = (dst, mod, content) =>
    spawnSync("bash", ["-c", capturedSnippet, "_", pamDir, dst, mod, content], { encoding: "utf8", env })
  const badMod = runSnippet(serviceFile, "pam_evil.so", good.replace("pam_glance.so", "pam_evil.so"))
  check("root side rejects unapproved module",
    badMod.status !== 0 && badMod.stderr.includes("invalid module: pam_evil.so") && !fs.existsSync(serviceFile),
    `status=${badMod.status} stderr=${badMod.stderr}`)
  const mismatch = runSnippet(serviceFile, "pam_howdy.so", good)
  check("root side rejects content whose auth line names a different module",
    mismatch.status !== 0 && mismatch.stderr.includes("content does not name module")
      && !fs.existsSync(serviceFile),
    `status=${mismatch.status} stderr=${mismatch.stderr}`)
  const badDst = runSnippet(path.join(pamDir, "other"), "pam_glance.so", good)
  check("root side rejects unexpected target path",
    badDst.status !== 0 && badDst.stderr.includes("unexpected target path")
      && !fs.existsSync(path.join(pamDir, "other")),
    `status=${badDst.status} stderr=${badDst.stderr}`)
})

withSandbox(({ serviceFile, run, installModule, modDir2 }) => {
  installModule("pam_glance.so")
  installModule("pam_howdy.so", modDir2)

  const def = run([], { fakeDirUid: 0, input: "y\n" })
  eq("both installed exits 0", def.status, 0)
  check("both installed prints a note mentioning --module howdy",
    def.stdout.includes("--module howdy"), def.stdout)
  eq("both installed defaults to pam_glance.so",
    fs.readFileSync(serviceFile, "utf8"), expectedContent("pam_glance.so"))

  fs.rmSync(serviceFile, { force: true })
  const howdy = run(["--module", "howdy"], { fakeDirUid: 0, input: "y\n" })
  eq("--module howdy exits 0", howdy.status, 0)
  eq("--module howdy selects pam_howdy.so from the second module dir",
    fs.readFileSync(serviceFile, "utf8"), expectedContent("pam_howdy.so"))
})

withSandbox(({ howdyConfig, run, installModule }) => {
  installModule("pam_howdy.so")
  const warned = r => r.stdout.includes("workaround = off")
  fs.writeFileSync(howdyConfig, "[core]\nworkaround = input\n")
  check("howdy without workaround = off warns before the prompt",
    warned(run(["--module", "howdy"], { fakeDirUid: 0, input: "n\n" })), "no warning")
  fs.writeFileSync(howdyConfig, "[core]\n  workaround = off  \n")
  check("howdy with workaround = off does not warn",
    !warned(run(["--module", "howdy"], { fakeDirUid: 0, input: "n\n" })), "unexpected warning")
})

// -------------------------------------------------------------------------
// Existing targets: regular file, symlink, directory, FIFO
// -------------------------------------------------------------------------

withSandbox(({ serviceFile, run, installModule }) => {
  installModule("pam_glance.so")
  fs.writeFileSync(serviceFile, "\x1b[31mOLD\x1b[0m\n", { mode: 0o644 })
  const r = run([], { fakeDirUid: 0, input: "n\n" })
  check("existing file is announced and shown with control characters escaped",
    r.stdout.includes("replaces the existing file") && !r.stdout.includes("\x1b")
      && r.stdout.includes("^[[31mOLD^[[0m"), r.stdout)
  eq("declining replacement makes zero sudo calls", r.sudoCalls.length, 0)
  const acc = run([], { fakeDirUid: 0, input: "y\n" })
  eq("confirming replacement writes the new content",
    fs.readFileSync(serviceFile, "utf8"), expectedContent("pam_glance.so"))
  eq("confirming replacement exits 0", acc.status, 0)
})

withSandbox(({ root, serviceFile, run, installModule }) => {
  installModule("pam_glance.so")
  const target = path.join(root, "secret-target.txt")
  fs.writeFileSync(target, "SECRET_TARGET_SENTINEL\n", { mode: 0o644 })
  fs.symlinkSync(target, serviceFile)

  const decl = run([], { fakeDirUid: 0, input: "n\n" })
  check("symlink preview says it will be replaced without reading the target",
    decl.stdout.includes("replaces a symlink") && !decl.stdout.includes("SECRET_TARGET_SENTINEL"),
    decl.stdout)
  check("declining leaves the symlink intact", fs.lstatSync(serviceFile).isSymbolicLink(), "")

  const acc = run([], { fakeDirUid: 0, input: "y\n" })
  eq("confirming symlink replacement exits 0", acc.status, 0)
  check("symlink is replaced with a regular file",
    !fs.lstatSync(serviceFile).isSymbolicLink() && fs.lstatSync(serviceFile).isFile(), "")
  eq("replaced file has the PAM bytes", fs.readFileSync(serviceFile, "utf8"), expectedContent("pam_glance.so"))
  eq("symlink target is left untouched", fs.readFileSync(target, "utf8"), "SECRET_TARGET_SENTINEL\n")
})

withSandbox(({ serviceFile, run, installModule }) => {
  installModule("pam_glance.so")
  fs.mkdirSync(serviceFile, { mode: 0o755 })
  const r = run([], { fakeDirUid: 0, input: "y\n" })
  check("real directory at service_file is refused",
    r.status !== 0 && /is a directory/.test(r.stderr), `status=${r.status} stderr=${r.stderr}`)
  eq("real directory makes zero sudo calls", r.sudoCalls.length, 0)
})

withSandbox(({ serviceFile, run, installModule }) => {
  installModule("pam_glance.so")
  eq("mkfifo creates scratch FIFO", spawnSync(REAL_MKFIFO, [serviceFile]).status, 0)
  const r = run([], { fakeDirUid: 0, input: "y\n", timeout: 5000 })
  check("FIFO at service_file is refused without hanging",
    r.signal === null && r.status !== 0 && /not a regular file/.test(r.stderr),
    `status=${r.status} signal=${r.signal} stderr=${r.stderr}`)
  eq("FIFO makes zero sudo calls", r.sudoCalls.length, 0)
})

// -------------------------------------------------------------------------
// --remove (uses unshimmed real stat)
// -------------------------------------------------------------------------

withSandbox(({ root, serviceFile, run }) => {
  const missing = run(["--remove"])
  eq("--remove on missing file exits 0", missing.status, 0)
  eq("--remove on missing file makes zero sudo calls", missing.sudoCalls.length, 0)

  fs.mkdirSync(serviceFile, { mode: 0o755 })
  const dirRes = run(["--remove"], { input: "y\n" })
  check("--remove refuses a real directory",
    dirRes.status !== 0 && /is a directory/.test(dirRes.stderr), dirRes.stderr)
  eq("--remove on real directory makes zero sudo calls", dirRes.sudoCalls.length, 0)
  fs.rmdirSync(serviceFile)

  fs.writeFileSync(serviceFile, expectedContent("pam_glance.so"), { mode: 0o644 })
  const decl = run(["--remove"], { input: "n\n" })
  eq("--remove decline exits 0", decl.status, 0)
  eq("--remove decline makes zero sudo calls", decl.sudoCalls.length, 0)
  check("--remove decline leaves file intact", fs.existsSync(serviceFile), "")

  const acc = run(["--remove"], { input: "y\n" })
  eq("--remove confirm exits 0", acc.status, 0)
  eq("--remove confirm invokes sudo once", acc.sudoCalls.length, 1)
  check("--remove confirm deletes the file", !fs.existsSync(serviceFile), "")
  check('--remove confirm reminds user to turn off "Unlock with face"',
    acc.stdout.includes('"Unlock with face"'), acc.stdout)

  // Symlink removal deletes only the symlink.
  const target = path.join(root, "keep-me.txt")
  fs.writeFileSync(target, "keep\n", { mode: 0o644 })
  fs.symlinkSync(target, serviceFile)
  const symRm = run(["--remove"], { input: "y\n" })
  eq("--remove on symlink exits 0", symRm.status, 0)
  check("--remove removes symlink and leaves target intact",
    !fs.existsSync(serviceFile) && fs.readFileSync(target, "utf8") === "keep\n", "")
})

done()
