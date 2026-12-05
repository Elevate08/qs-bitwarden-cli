#!/usr/bin/env node
// Limits of the Omarchy plugin marketplace's automated checks, checked here so
// CI fails before a release does. The security baseline reads every text file
// it scans in full and refuses the whole repository when one is over 512 KiB
// (securityFileByteLimit in its scripts/security-baseline-limits.mjs); 2.0.0's
// Service.qml was, so the baseline never ran. Its QML check also flags a bare
// `Color.` (qt612-unqualified-color): Qt 6.12's own Color type can shadow the
// shell's, so the palette is read as Commons.Color, as the built-ins do.
//
//   node tests/marketplace-limits.test.js

const { createSuite, repoRoot } = require("./harness")
const fs = require("fs")
const path = require("path")
const { execFileSync } = require("child_process")

const { check, done } = createSuite("marketplace-limits")

// The scanner's own scope (scripts/security-baseline-scope.mjs): files outside
// these directories that have one of these extensions, no extension, or the
// executable bit. An executable over the limit is probed as a binary instead.
const fileByteLimit = 512 * 1024
const excludedDirectories = new Set([".github", "coverage", "docs", "fixtures", "node_modules", "spec", "specs", "test", "tests"])
const scannedExtensions = new Set([".bash", ".cjs", ".desktop", ".fish", ".js", ".lua", ".mjs", ".pl", ".py", ".qml", ".rb",
  ".service", ".sh", ".sudoers", ".toml", ".yaml", ".yml", ".zsh"])

const tracked = execFileSync("git", ["ls-files", "-s", "-z"], { cwd: repoRoot, encoding: "utf8" })
  .split("\0").filter(Boolean).map(line => {
    const [meta, file] = line.split("\t")
    return { mode: meta.split(" ")[0], file }
  })
const scanned = tracked.filter(({ mode, file }) => {
  const parts = file.split("/")
  if (parts.slice(0, -1).some(p => excludedDirectories.has(p))) return false
  const base = parts[parts.length - 1]
  return mode === "100755" || !base.includes(".") || scannedExtensions.has(path.extname(base))
})
const oversized = scanned
  .map(({ mode, file }) => ({ mode, file, size: fs.statSync(path.join(repoRoot, file)).size }))
  .filter(({ mode, size }) => size > fileByteLimit && mode !== "100755")
check("every file the security baseline reads is within its 512 KiB limit",
  oversized.length === 0, oversized.map(f => `${f.file}: ${f.size} bytes`).join(", "))

// The QML check's rule, over code only (comments and strings are blanked), in
// every plugin QML file outside the directories it skips.
const blank = src => src.replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'/g, " ")
const bare = tracked.filter(({ file }) => file.endsWith(".qml") && !file.split("/").slice(0, -1).some(p => excludedDirectories.has(p)))
  .filter(({ file }) => /(?<![.\w$])Color\.[a-z]/.test(blank(fs.readFileSync(path.join(repoRoot, file), "utf8"))))
check("the palette is read as Commons.Color, never a bare Color that Qt 6.12 shadows",
  bare.length === 0, bare.map(f => f.file).join(", "))

done()
