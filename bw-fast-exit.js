// bw-fast-exit.js -- preloaded into `bw` through NODE_OPTIONS (bwNodeOptions()
// in BitwardenModel.js) so it exits as soon as it has answered.
//
// The CLI prints its result and records process.exitCode, then idles about
// 2 s while rxjs timers drain before Node exits; every caller waits on that
// exit. Once the exit code is set the command has answered, so this flushes
// stdout and exits with that code.
//
// Not while a file request is in flight, though. bw still saves state after
// answering, and each save takes a lock: `mkdir data.json.lock`, two more
// requests, and only then does proper-lockfile note the lock for removal on
// exit; a release forgets it before the `rmdir` lands. An exit inside either
// leaves the directory behind, and every bw after that waits until it counts
// as stale, 10 s.
//
// NODE_OPTIONS reaches every process in a pipeline, including the `node -e`
// validators, so it acts only inside the Bitwarden CLI's own entry point, and
// never in `bw serve`, which runs until stopped.

"use strict"

;(function () {
  var entry = ""
  try {
    entry = require("fs").realpathSync(process.argv[1] || "")
  } catch (e) {
    return
  }
  if (!/[\\/]@bitwarden[\\/]cli[\\/]build[\\/]bw\.js$/.test(entry)) return

  var args = process.argv.slice(2)
  for (var i = 0; i < args.length; i++) {
    if (args[i].charAt(0) === "-") continue
    if (args[i] === "serve") return
    break
  }

  // Without the API (Node before 17.3) nothing is known to be in flight.
  function fileRequestInFlight() {
    if (typeof process.getActiveResourcesInfo !== "function") return false
    var active = process.getActiveResourcesInfo()
    for (var i = 0; i < active.length; i++) {
      if (active[i] === "FSReqCallback" || active[i] === "FSReqPromise") return true
    }
    return false
  }

  var flushing = false
  var poll = setInterval(function () {
    if (flushing || process.exitCode === undefined || fileRequestInFlight()) return
    flushing = true
    var code = process.exitCode
    process.stdout.write("", function () {
      // A save may have begun while stdout drained: wait for it as well.
      if (fileRequestInFlight()) { flushing = false; return }
      process.exit(code)
    })
  }, 10)
  // Never what keeps bw alive.
  poll.unref()
})()
