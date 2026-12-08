// Claude Code status line for macOS. Reads the session JSON on stdin and
// prints two lines:
//   1: user@host in <dir> on <branch> <flags, ahead/behind> +added -deleted
//   2: <model> <effort> at <context bar> NN% (tokens) caching ↓read ↑write (cache expiry)
//      using [<5-hour bar> NN% (reset)] <7-day bar> NN% (reset)
// Colors are ANSI named colors and follow the terminal theme, except the
// model (orange) and usage (pink), which are fixed truecolor.
//
// Build: swiftc -O -swift-version 5 -o claude-statusline statusline.swift
// (swiftc ships in the Command Line Tools, which git on macOS needs anyway.)
//
// Usage windows: the harness passes rate_limits from each session's own last
// API response, so sessions disagree. Every render merges the harness value
// into a shared cache only when it was observed later than the cached one,
// and draws from the cache, so one active session keeps every session's line
// current. GET /api/oauth/usage, the endpoint /usage uses and not a
// documented API, is polled only as a backup: when the cache has stood still
// for UPOLL seconds or a reset time has passed. Its rate limiting is
// aggressive and a lockout lasts minutes, so a failure backs off (Retry-After,
// then doubling) and leaves its reason in last-error.
//
// Processes are started with posix_spawn: Foundation's Process costs more
// than the whole render.

import Darwin
import Foundation

// MARK: - environment and cache layout

let env = ProcessInfo.processInfo.environment
let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
// Never put a folder ahead of the caller's PATH: the tests put their curl and security stand-ins first.
if (env["PATH"] ?? "").isEmpty { setenv("PATH", "/usr/bin:/bin", 1) }

let cacheRoot = env["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.cache"
let UDIR = cacheRoot + "/claude-statusline"
let UFILE = UDIR + "/usage-7d.tsv"    // pct \t reset \t observed (epoch seconds)
let U5FILE = UDIR + "/usage-5h.tsv"   // same fields for the 5-hour window
let ULOCK = UDIR + "/refresh.lock"    // mkdir is atomic: one poll across sessions
let UERR = UDIR + "/last-error"       // why the last poll failed
let UMERR = UDIR + "/merge-error"     // why the merge could not date a harness value
let USTATE = UDIR + "/poll.state"     // next allowed attempt (epoch) and last backoff
let GDIR = UDIR + "/git"
let UPOLL = 300                       // poll interval, and minimum spacing of attempts
let UBOFF = 600                       // first failure backoff; doubles up to UBMAX
let UBMAX = 1800
let GMAX = 300                        // an idle session redraws cached git this long
let pid = getpid()

func now() -> Int { Int(time(nil)) }

// MARK: - files

func mtime(_ path: String) -> Int? {
    var st = stat()
    return stat(path, &st) == 0 ? Int(st.st_mtimespec.tv_sec) : nil
}

// Nanosecond mtime as text, a cache key only; nil when the file exists but
// cannot be stat'ed, "none" when it does not exist.
func mtimeMark(_ path: String) -> String? {
    var st = stat()
    if stat(path, &st) != 0 { return errno == ENOENT ? "none" : nil }
    return "\(st.st_mtimespec.tv_sec).\(String(format: "%09ld", st.st_mtimespec.tv_nsec))"
}

func readText(_ path: String) -> String? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    return String(decoding: d, as: UTF8.self)
}

@discardableResult
func writeAtomic(_ path: String, _ text: String) -> Bool {
    let tmp = "\(path).\(pid)"
    guard FileManager.default.createFile(atPath: tmp, contents: Data(text.utf8)) else { return false }
    if rename(tmp, path) != 0 { unlink(tmp); return false }
    return true
}

func mkdirs(_ path: String) -> Bool {
    (try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)) != nil
}

func stamp() -> String {
    var t = time(nil); var tmv = tm(); localtime_r(&t, &tmv)
    var buf = [CChar](repeating: 0, count: 32)
    strftime(&buf, buf.count, "%Y-%m-%d %H:%M:%S", &tmv)
    return String(cString: buf)
}

func ufail(_ msg: String) { _ = mkdirs(UDIR); writeAtomic(UERR, "\(stamp()) \(msg)\n") }
func mfail(_ msg: String) { _ = mkdirs(UDIR); writeAtomic(UMERR, "\(stamp()) \(msg)\n") }

// MARK: - processes

func exitCode(_ st: Int32) -> Int32 { (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f) }

// Runs argv (looked up on PATH) and returns its exit code and stdout; stderr
// is discarded. nil when it could not be started.
func capture(_ argv: [String], stdin input: String? = nil) -> (Int32, String)? {
    var out: [Int32] = [-1, -1]
    var inp: [Int32] = [-1, -1]
    guard pipe(&out) == 0 else { return nil }
    if input != nil, pipe(&inp) != 0 { close(out[0]); close(out[1]); return nil }
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
    if input != nil { posix_spawn_file_actions_adddup2(&fa, inp[0], 0) }
    else { posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0) }
    posix_spawn_file_actions_adddup2(&fa, out[1], 1)
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
    let cargs = argv.map { strdup($0) } + [nil]
    var child = pid_t()
    let rc = posix_spawnp(&child, argv[0], &fa, &attr, cargs, environ)
    cargs.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    close(out[1])
    if input != nil { close(inp[0]) }
    guard rc == 0 else { close(out[0]); if input != nil { close(inp[1]) }; return nil }
    if let input = input {
        let bytes = Array(input.utf8)
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBufferPointer { write(inp[1], $0.baseAddress, $0.count) }
            if n <= 0 { break }
            off += n
        }
        close(inp[1])
    }
    var data = [UInt8]()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(out[0], &buf, buf.count)
        if n > 0 { data.append(contentsOf: buf[0..<n]) } else if n < 0 && errno == EINTR { continue } else { break }
    }
    close(out[0])
    var st: Int32 = 0
    while waitpid(child, &st, 0) < 0 && errno == EINTR {}
    return (exitCode(st), String(decoding: data, as: UTF8.self))
}

// Starts argv in its own session with no inherited descriptors and does not
// wait: Claude Code waits for the status line's stdout to close.
func spawnDetached(_ argv: [String]) {
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
    let cargs = argv.map { strdup($0) } + [nil]
    var child = pid_t()
    _ = posix_spawn(&child, argv[0], &fa, &attr, cargs, environ)
    cargs.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
}

func selfPath() -> String {
    var size: UInt32 = 4096
    var buf = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buf, &size) == 0 else { return CommandLine.arguments[0] }
    return String(cString: buf)
}

// MARK: - usage cache

struct Win { var pct = -1; var reset = 0; var obs = 0 }

// A field that is not a number is reset alone: a truncated field would make
// every comparison false and the merge could never repair that window.
func readWin(_ path: String) -> Win {
    var w = Win()
    guard let t = readText(path) else { return w }
    let f = t.split(separator: "\n", omittingEmptySubsequences: false).first?
        .split(separator: "\t", omittingEmptySubsequences: false).map(String.init) ?? []
    func num(_ i: Int) -> Int? { i < f.count && !f[i].isEmpty && f[i].allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(f[i]) : nil }
    w.pct = num(0) ?? -1
    w.reset = num(1) ?? 0
    w.obs = num(2) ?? 0
    return w
}

func writeWin(_ path: String, _ w: Win) -> Bool { writeAtomic(path, "\(w.pct)\t\(w.reset)\t\(w.obs)\n") }

// "2026-12-06T10:00:00.123Z" or "...+00:00" to epoch; nil for anything else,
// another offset included: better no value than an invented reset time.
func epochUTC(_ s: String) -> Int? {
    var t = s
    if t.hasSuffix("+00:00") { t = String(t.dropLast(6)) + "Z" }
    guard t.hasSuffix("Z") else { return nil }
    if let dot = t.firstIndex(of: ".") { t = String(t[..<dot]) + "Z" }
    var tmv = tm()
    guard t.withCString({ strptime($0, "%Y-%m-%dT%H:%M:%SZ", &tmv) }) != nil else { return nil }
    return Int(timegm(&tmv))
}

// When the harness value was observed: the time of the transcript's last real
// response, since the harness replaces its limits wholesale on every
// response. Side calls, subagents and the startup prefetch leave nothing in
// the transcript, which makes a value look older than it is: the safe
// direction. Error and synthetic entries are not responses. Only the last
// 1 MB is read.
func transcriptObs(_ path: String) -> Int? {
    guard let fh = FileHandle(forReadingAtPath: path) else {
        mfail("transcript timestamp unreadable: \(path)"); return nil
    }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    let start = size > 1_048_576 ? size - 1_048_576 : 0
    try? fh.seek(toOffset: start)
    let data = fh.readDataToEndOfFile()
    for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              o["type"] as? String == "assistant",
              (o["isApiErrorMessage"] as? Bool) != true,
              ((o["message"] as? [String: Any])?["model"] as? String) != "<synthetic>" else { continue }
        guard let ts = o["timestamp"] as? String, let e = epochUTC(ts) else {
            mfail("transcript timestamp not epoch: \(path)"); return nil
        }
        return e
    }
    return nil
}

// MARK: - poll (run as `claude-statusline --refresh-usage`)

func refreshUsage() -> Int32 {
    guard mkdirs(UDIR) else { return 1 }
    // Leave the session's directory at once: a process sitting in a folder
    // shows as holding it (git worktree tools refuse to remove it) for as
    // long as the request takes.
    guard chdir(UDIR) == 0 else { return 1 }
    if mkdir(ULOCK, 0o755) != 0 {
        if let m = mtime(ULOCK), now() - m > 120 { rmdir(ULOCK) }   // reclaim a dead lock
        return 1
    }
    let tmp = "\(UDIR)/.tmp.\(pid)", hdr = "\(UDIR)/.hdr.\(pid)"
    defer { rmdir(ULOCK); unlink(tmp); unlink(hdr) }

    // A reused PID can leave an old header file behind, whose Retry-After this
    // run would then read: remove it first. Also sweep leftovers of runs
    // killed before their cleanup ran, while holding the lock.
    unlink(hdr)
    if let names = try? FileManager.default.contentsOfDirectory(atPath: UDIR) {
        let cutoff = now() - 3600
        // .tmp. and .hdr. files, and the "<name>.<pid>" files writeAtomic leaves
        // when it is killed between writing and renaming.
        for n in names where n.hasPrefix(".tmp.") || n.hasPrefix(".hdr.")
            || n.range(of: #"\.[0-9]+$"#, options: .regularExpression) != nil {
            let p = UDIR + "/" + n
            if let m = mtime(p), m < cutoff { unlink(p) }
        }
    }

    // A failure pushes the next allowed attempt back and the render gate
    // honors it, so a trigger that stays true cannot flood the endpoint. A
    // longer 429 Retry-After wins over the backoff (capped at 86400). The gate
    // repeats here so a direct call cannot break the spacing either.
    let state = (readText(USTATE) ?? "").split(separator: " ").map { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    let nextOK = state.count > 0 ? state[0] ?? 0 : 0
    let lastBackoff = state.count > 1 ? state[1] ?? 0 : 0
    if now() < nextOK { return 1 }
    func failState(_ msg: String) -> Int32 {
        var nb = UBOFF
        if lastBackoff > 0 { nb = min(lastBackoff * 2, UBMAX) }
        var ra = 0
        for l in (readText(hdr) ?? "").split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let parts = l.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "retry-after" {
                ra = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                break
            }
        }
        ra = min(ra, 86400)
        let delay = max(nb, ra, UPOLL)
        writeAtomic(USTATE, "\(now() + delay) \(nb)\n")
        ufail(msg)
        return 1
    }

    guard let (sc, cred) = capture(["security", "find-generic-password", "-s", "Claude Code-credentials", "-w"]),
          sc == 0, !cred.isEmpty else { return failState("credentials not readable") }
    guard let cj = try? JSONSerialization.jsonObject(with: Data(cred.utf8)) as? [String: Any],
          let token = (cj["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String, !token.isEmpty
    else { return failState("no accessToken in credentials") }

    // The token goes to curl on stdin (-H @-), not in its arguments, which
    // any process can list.
    let pt = now()   // a polled value is observed when the request is sent
    let code = capture(["curl", "-sS", "-o", tmp, "-D", hdr, "-w", "%{http_code}", "--max-time", "8",
                        "-H", "@-", "-H", "Content-Type: application/json",
                        "-H", "anthropic-beta: oauth-2025-04-20",
                        "https://api.anthropic.com/api/oauth/usage"],
                       stdin: "Authorization: Bearer \(token)\n")?.1 ?? ""
    guard code == "200" else { return failState("GET /api/oauth/usage -> \(code.isEmpty ? "no-response" : code)") }

    // utilization here is already 0-100 (the response headers carry 0-1). A
    // null window becomes -1, which records that it was not reported.
    func parse(_ w: Any?) -> (Int, Int)? {
        guard let w = w as? [String: Any] else { return (-1, 0) }
        let pct = (w["utilization"] as? NSNumber).map { Int(floor($0.doubleValue)) } ?? -1
        guard let r = w["resets_at"], !(r is NSNull) else { return (pct, 0) }
        guard let rs = r as? String, let e = epochUTC(rs) else { return nil }
        return (pct, e)
    }
    guard let body = FileManager.default.contents(atPath: tmp),
          let j = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let s7 = parse(j["seven_day"]), let s5 = parse(j["five_hour"])
    else { return failState("unexpected usage payload") }

    // Same rule as the render merge: the later observation wins. A render may
    // have written a harness value observed after this request was sent.
    var w7 = readWin(UFILE)
    if pt > w7.obs { w7 = Win(pct: s7.0, reset: s7.1, obs: pt) }
    guard writeWin(UFILE, w7) else { return failState("cache not writable") }
    var w5 = readWin(U5FILE)
    if pt > w5.obs { w5 = Win(pct: s5.0, reset: s5.1, obs: pt) }
    guard writeWin(U5FILE, w5) else { return failState("cache not writable") }
    unlink(UERR)
    writeAtomic(USTATE, "\(now() + UPOLL) 0\n")
    return 0
}

if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "--refresh-usage" {
    exit(refreshUsage())
}

// MARK: - input

let inputData = FileHandle.standardInput.readDataToEndOfFile()
guard let input = try? JSONSerialization.jsonObject(with: inputData) as? [String: Any] else {
    // Out of spec: say so on the line itself rather than draw invented values.
    print("claude-statusline: stdin is not session JSON")
    exit(1)
}

func obj(_ o: Any?, _ key: String) -> [String: Any]? { (o as? [String: Any])?[key] as? [String: Any] }
func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

let cwd = (obj(input, "workspace")?["current_dir"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    ?? (input["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? home
var model = (obj(input, "model")?["display_name"] as? String) ?? "?"
let ctx = obj(input, "context_window")
let ctxp = Int(floor(num(ctx?["used_percentage"]) ?? 0))
let usage = obj(ctx, "current_usage")
let cread = num(usage?["cache_read_input_tokens"]).map { Int($0) }    // nil: no value yet
let cwrite = num(usage?["cache_creation_input_tokens"]).map { Int($0) }
// The tokens behind used_percentage, by Claude Code's own formula; a missing
// part leaves no value rather than a smaller sum.
let cused: Int? = {
    guard let i = num(usage?["input_tokens"]).map({ Int($0) }), let r = cread, let w = cwrite else { return nil }
    return i + r + w
}()
let rl = obj(input, "rate_limits")
func harness(_ key: String) -> (Int, Int) {
    guard let w = obj(rl, key), let p = num(w["used_percentage"]) else { return (-1, 0) }
    return (Int(floor(p)), Int(num(w["resets_at"]) ?? 0))
}
let (r7, r7r) = harness("seven_day")
let (r5, r5r) = harness("five_hour")
let effort = obj(input, "effort")?["level"] as? String
let cexp = Int(floor(num(obj(input, "prompt_cache")?["expires_at"]) ?? 0))
let tpath = (input["transcript_path"] as? String) ?? ""

// display_name carries "(1M context)" whenever model.id has the [1m] tag,
// which comes and goes between sessions on the same window size.
for tag in [" (1M context)", " (2M context)"] where model.hasSuffix(tag) { model = String(model.dropLast(tag.count)) }
if let e = effort, !e.isEmpty { model += " " + e }

// MARK: - git

struct GitState {
    var root = "", branch = "", ahead = 0, behind = 0
    var staged = 0, modified = 0, untracked = 0, deleted = 0, added = 0, removed = 0
}

// The repository root is the nearest ancestor holding .git (a directory, or a
// file in a linked worktree or submodule), found without starting git, from
// the physical cwd since git reports the physical root. A directory outside
// any repository then costs no process at all.
func repoRoot() -> String? {
    guard let real = realpath(cwd, nil) else { return nil }
    var dir = String(cString: real)
    free(real)
    while true {
        if access(dir + "/.git", F_OK) == 0 { return dir }
        if dir == "/" { return nil }
        dir = (dir as NSString).deletingLastPathComponent
    }
}

// Runs git; ok is false when status or diff-files failed, and such a result is
// not cached.
func gitCompute() -> (GitState, Bool) {
    var g = GitState()
    guard let root = repoRoot() else { return (g, true) }
    g.root = root
    var ok = true
    // diff-files only has lines to count when status shows a change in the
    // working tree (second column) or an unmerged path.
    var worktreeChanged = false
    if let (c, st) = capture(["git", "--no-optional-locks", "-C", cwd, "-c", "core.fsmonitor=false",
                              "status", "--porcelain=v2", "--branch"]), c == 0 {
        for ln in st.split(separator: "\n") {
            if ln.hasPrefix("# branch.head ") { g.branch = String(ln.dropFirst(14)) }
            else if ln.hasPrefix("# branch.ab ") {
                let p = ln.dropFirst(12).split(separator: " ")
                if p.count == 2 { g.ahead = Int(p[0].dropFirst()) ?? 0; g.behind = Int(p[1].dropFirst()) ?? 0 }
            } else if ln.hasPrefix("1 ") || ln.hasPrefix("2 ") {
                let xy = Array(ln.dropFirst(2).prefix(2))
                if xy.count == 2 {
                    if xy[0] != "." { g.staged = 1 }
                    if xy[1] == "M" { g.modified = 1 }
                    if xy[0] == "D" || xy[1] == "D" { g.deleted = 1 }
                    if xy[1] != "." { worktreeChanged = true }
                }
            } else if ln.hasPrefix("u ") { g.modified = 1; worktreeChanged = true }
            else if ln.hasPrefix("? ") { g.untracked = 1 }
        }
    } else { ok = false; worktreeChanged = true }
    if g.branch.isEmpty, let (c, b) = capture(["git", "-C", cwd, "symbolic-ref", "--short", "HEAD"]), c == 0 {
        g.branch = b.trimmingCharacters(in: .newlines)
    }
    // Never `git diff` here: even with --no-optional-locks it takes index.lock
    // and rewrites the index, colliding with git commands the person runs.
    // The plumbing diff-files does not write the index.
    if worktreeChanged {
        if let (c, nd) = capture(["git", "-C", cwd, "-c", "core.fsmonitor=false", "diff-files", "--numstat"]), c == 0 {
            for ln in nd.split(separator: "\n") {
                let f = ln.split(separator: "\t")
                if f.count >= 2 { g.added += Int(f[0]) ?? 0; g.removed += Int(f[1]) ?? 0 }
            }
        } else { ok = false }
    }
    return (g, ok)
}

// The per-session cache: an idle session redraws it as long as it was computed
// in the same directory, from an unchanged transcript, less than GMAX seconds
// ago. Every open session renders every few seconds, and a full status in a
// large repository is expensive.
func gitLoad(_ path: String, _ tmark: String, _ t: Int) -> GitState? {
    guard let text = readText(path) else { return nil }
    let l = text.components(separatedBy: "\n")
    guard l.count >= 13, l[0] == cwd, l[1] == tmark else { return nil }
    var n = [Int]()
    for i in [2, 5, 6, 7, 8, 9, 10, 11, 12] {
        guard !l[i].isEmpty, l[i].allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(l[i]) else { return nil }
        n.append(v)
    }
    guard n[0] <= t, t - n[0] < GMAX else { return nil }
    return GitState(root: l[3], branch: l[4], ahead: n[1], behind: n[2], staged: n[3], modified: n[4],
                    untracked: n[5], deleted: n[6], added: n[7], removed: n[8])
}

var t0 = now()
var gfile = "", tmark = ""
if !tpath.isEmpty, let m = mtimeMark(tpath) {
    tmark = m
    var base = (tpath as NSString).lastPathComponent
    if base.hasSuffix(".jsonl") { base = String(base.dropLast(6)) }
    gfile = GDIR + "/" + base
}
var git: GitState
if !gfile.isEmpty, let cached = gitLoad(gfile, tmark, t0) {
    git = cached
} else {
    let (g, ok) = gitCompute()
    git = g
    if !gfile.isEmpty && ok {
        // Only a session's first write sweeps records unused for a day; a live
        // session rewrites its own every GMAX.
        if access(gfile, F_OK) != 0, mkdirs(GDIR), let names = try? FileManager.default.contentsOfDirectory(atPath: GDIR) {
            for n in names { let p = GDIR + "/" + n; if let m = mtime(p), m < now() - 86400 { unlink(p) } }
        }
        let lines = [cwd, tmark, String(t0), g.root, g.branch, String(g.ahead), String(g.behind),
                     String(g.staged), String(g.modified), String(g.untracked), String(g.deleted),
                     String(g.added), String(g.removed)]
        writeAtomic(gfile, lines.joined(separator: "\n") + "\n")
    }
}

// MARK: - directory: repo root name + path inside it, last three segments

var disp: String
if !git.root.isEmpty {
    // git prints the physical root; a cwd reached through a symlink (/tmp,
    // /var) only shares a prefix with it once resolved.
    var rel: String? = cwd.hasPrefix(git.root) ? String(cwd.dropFirst(git.root.count)) : nil
    if rel == nil, let real = realpath(cwd, nil) {
        let r = String(cString: real); free(real)
        rel = r.hasPrefix(git.root) ? String(r.dropFirst(git.root.count)) : r
    }
    disp = (git.root as NSString).lastPathComponent + (rel ?? "")
} else if cwd == home {
    disp = "~"
} else if cwd.hasPrefix(home + "/") {
    disp = "~" + cwd.dropFirst(home.count)
} else {
    disp = cwd
}
let segs = disp.split(separator: "/")
if segs.count > 3 { disp = segs.suffix(3).joined(separator: "/") }

// MARK: - rendering

let R = "\u{1b}[0;37m"   // the reset re-applies color 7: an uncolored piece inherits Claude Code's dim color
let L = "\u{1b}[34m", Y = "\u{1b}[33m", C = "\u{1b}[36m", M = "\u{1b}[35m"
let G = "\u{1b}[32m", E = "\u{1b}[31m"
let B = "\u{1b}[38;2;247;140;108m"   // orange #F78C6C, fixed: model
let P = "\u{1b}[38;2;255;156;172m"   // pink #ff9cac, fixed: usage

func bar(_ p: Int) -> String {
    let eighths = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
    let u = min(64, max(0, Int(Double(p) / 100 * 64 + 0.5)))
    let full = u / 8, rest = u % 8
    var s = String(repeating: "█", count: full)
    if rest > 0 { s += eighths[rest] }
    return s + String(repeating: " ", count: 8 - full - (rest > 0 ? 1 : 0))
}
// current_usage is null before the first API call and right after /compact:
// no value is kept apart from a measured 0.
func hum(_ v: Int?) -> String {
    guard let t = v else { return "-" }
    if t == 0 { return "0k" }
    if t >= 1_000_000 { return String(format: "%.1fM", Double(t) / 1_000_000) }
    if t >= 1000 { return String(format: "%.1fk", Double(t) / 1000) }
    return String(t)
}
func remain(_ at: Int, _ t: Int) -> String {
    let d = max(0, at - t)
    let dd = d / 86400, hh = (d % 86400) / 3600, mm = (d % 3600) / 60
    var o = ""
    if dd > 0 { o += "\(dd)d" }
    if dd > 0 || hh > 0 { o += "\(hh)h" }
    return o + "\(mm)m"
}

// A failed hostname leaves the host out rather than inventing a machine name:
// the line is there to say which context this is.
var hbuf = [CChar](repeating: 0, count: 256)
let host = gethostname(&hbuf, hbuf.count) == 0
    ? String(cString: hbuf).split(separator: ".").first.map(String.init) ?? "" : ""
let user = env["USER"].flatMap { $0.isEmpty ? nil : $0 }
    ?? getpwuid(getuid()).map { String(cString: $0.pointee.pw_name) } ?? ""
var l1 = "\(Y)\(user)\(host.isEmpty ? "" : "@" + host)\(R) in \(C)\(disp)\(R)"
if !git.branch.isEmpty {
    l1 += " on \(M)\u{f418} \(git.branch)\(R)"
    var grp = ""
    if git.staged == 1 { grp += "+" }
    if git.modified == 1 { grp += "!" }
    if git.untracked == 1 { grp += "?" }
    if git.deleted == 1 { grp += "✘" }
    if git.ahead > 0 { grp += "⇡\(git.ahead)" }
    if git.behind > 0 { grp += "⇣\(git.behind)" }
    if !grp.isEmpty { l1 += " \(M)\(grp)\(R)" }
    if git.added > 0 { l1 += " \(G)+\(git.added)\(R)" }
    if git.removed > 0 { l1 += " \(E)-\(git.removed)\(R)" }
}

var l2 = "\(B)\(model)\(R) at \(L)\(bar(ctxp)) \(ctxp)% (\(hum(cused)))\(R)"
t0 = now()
var ccd = ""
if cexp > 0 {
    let left = cexp - t0
    let s = left <= 0 ? "expired" : left < 60 ? "\(left)s" : remain(cexp, t0)
    ccd = "\u{1b}[0m (\(s))\(R)"   // uncolored: Claude Code draws it in its dim color
}
l2 += " caching \(G)↓\(hum(cread))\(R) \(E)↑\(hum(cwrite))\(R)\(ccd)"

// Merge one window's harness value into its cache file and return the merged
// value. One rule: the later observation wins. Freshness is never inferred
// from the reset time or the percentage, since a reset grant can lower the
// value while keeping the reset time. A harness value whose reset has passed
// is refused (reset 0 means unknown and passes). With no live value in the
// cache the harness value is taken whatever its observation time; an undated
// one goes in only then, as observed 0, and the next dated observation
// replaces it.
var obsCache: Int?? = nil
func mergeWin(_ path: String, _ hp: Int, _ hr: Int) -> Win {
    let d = readWin(path)
    let live = d.pct >= 0 && (d.reset == 0 || d.reset >= t0)
    guard hp >= 0, hr == 0 || hr >= t0, hp != d.pct || hr != d.reset else { return d }
    // The transcript mtime is no earlier than any entry in it, so an mtime at
    // or below the cached observation refuses the value without reading the
    // file. With no live value the observation must be recorded: floor -1.
    let floor = live ? d.obs : -1
    var obs: Int? = nil
    if !tpath.isEmpty, let m = mtime(tpath) {
        if m <= floor { return d }
        if obsCache == nil { obsCache = .some(transcriptObs(tpath)) }
        obs = obsCache!
    }
    guard !live || (obs.map { $0 > d.obs } ?? false) else { return d }
    let w = Win(pct: hp, reset: hr, obs: obs ?? 0)
    _ = mkdirs(UDIR)
    _ = writeWin(path, w)
    return w
}
if (r7 >= 0 || r5 >= 0) && tpath.isEmpty { mfail("rate_limits without transcript_path") }
let d5 = mergeWin(U5FILE, r5, r5r)
let d7 = mergeWin(UFILE, r7, r7r)

// Poll only when the cache has stood still for UPOLL seconds or a reset time
// has passed. The mtime is the last change of the value, an approximation of
// idleness: it also fires during light activity when the value holds for five
// minutes, which costs only the base interval. poll.state, left by the
// refresh whether it succeeded or failed, holds back any attempt before its
// time, so a trigger condition with a hole in it still cannot exceed that rate.
let uage = mtime(UFILE).map { now() - $0 } ?? 999_999
var need = uage > UPOLL
if d7.reset > 0 && t0 > d7.reset { need = true }
if d5.pct >= 0 && d5.reset > 0 && t0 > d5.reset { need = true }
if need, let st = readText(USTATE), let nok = st.split(separator: " ").first.flatMap({ Int($0) }), t0 < nok { need = false }
if need { spawnDetached([selfPath(), "--refresh-usage"]) }

// The 5-hour window shows only until its reset: an account that stops
// reporting it then loses the stale value on its own. The 7-day window keeps
// its last value, with (0m), until the poll that the passed reset triggers.
var use = ""
if d5.pct >= 0 && d5.reset > 0 && d5.reset >= t0 { use = "\(bar(d5.pct)) \(d5.pct)% (\(remain(d5.reset, t0)))" }
if d7.pct >= 0 {
    let cd7 = d7.reset > 0 ? " (\(remain(d7.reset, t0)))" : ""
    use += (use.isEmpty ? "" : " ") + "\(bar(d7.pct)) \(d7.pct)%\(cd7)"
}
if !use.isEmpty { l2 += " using \(P)\(use)\(R)" }

print(l1)
print(l2)
