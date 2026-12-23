.pragma library

function num(v) { return typeof v === "number" && isFinite(v) && v >= 0 ? v : 0 }
function clean(v) { return String(v === undefined || v === null ? "" : v).replace(/[<>&\n\r]/g, "").slice(0, 24) }
function gib(b) { return (b / 1073741824).toFixed(1) }
function disk(b) { return b >= 1e12 ? (b / 1e12).toFixed(2) + " TB" : Math.round(b / 1e9) + " GB" }
function rate(b) {
  return b >= 1e6 ? (b / 1e6).toFixed(1) + " MB/s" : b >= 1e3 ? Math.round(b / 1e3) + " KB/s" : Math.round(b) + " B/s"
}
function uptime(s) {
  var d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60)
  return d ? d + "d " + h + "h" : h ? h + "h " + m + "m" : m + "m"
}

// The address ends up in commands, so accept only http(s)://host or http(s)://host:port.
function address(v) {
  var s = String(v || "").trim().replace(/\/+$/, "")
  return /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?$/.test(s) ? s : ""
}

// Turns the server's reply into plain, bounded display values. Throws if it is not a stats reply.
function parse(raw) {
  var d = JSON.parse(raw)
  if (!d || typeof d.cpu !== "number" || !d.mem || !(d.mem.total > 0)) throw new Error("not a stats reply")
  var problems = []
  var states = { running: "Running", idle: "Idle", down: "Not running" }
  var services = (Array.isArray(d.services) ? d.services : []).slice(0, 8).map(function(s) {
    var name = clean(s.name), down = s.state === "down"
    if (down) problems.push(name + " is not running")
    return { name: name, value: states[s.state] || "Unknown", bad: down }
  })
  var disks = (Array.isArray(d.disks) ? d.disks : []).slice(0, 6).map(function(k) {
    var name = clean(k.name), total = num(k.total), free = num(k.free), gone = !k.mounted
    var full = !gone && total > 0 && free / total < 0.1
    if (gone) problems.push(name + " drive is not connected")
    if (full) problems.push(name + " drive is nearly full")
    return { name: name, value: gone ? "Not connected" : disk(free) + " free", bad: gone || full }
  })
  var pressure = { normal: "Normal", warning: "High", critical: "Critical" }[d.mem.pressure] || "Unknown"
  var tight = d.mem.pressure === "warning" || d.mem.pressure === "critical"
  if (tight) problems.push("Memory is running low")
  var used = num(d.mem.used)
  return {
    name: clean(d.name) || "Mac", cpu: Math.round(Math.min(100, num(d.cpu))), memGb: gib(used),
    memText: gib(used) + " of " + Math.round(d.mem.total / 1073741824) + " GB",
    memFraction: Math.min(1, used / d.mem.total), pressure: pressure, tight: tight,
    network: "↓ " + rate(num(d.rx)) + "  ↑ " + rate(num(d.tx)),
    uptime: uptime(Math.max(0, num(d.time) - num(d.mem.boot))),
    services: services, disks: disks, problems: problems
  }
}
