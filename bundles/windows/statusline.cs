// Claude Code status line for Windows. Reads the session JSON on stdin and
// prints two lines:
//   1: user@host in <dir> on <branch> <flags, ahead/behind> +added -deleted
//   2: <model> <effort> at <context bar> NN% (tokens) caching (read) (write) (cache expiry)
//      using [<5-hour bar> NN% (reset)] <7-day bar> NN% (reset)
// The same lines as the macOS build. Colors are ANSI named colors and follow
// the terminal theme, except the model (orange) and usage (pink), which are
// fixed truecolor.
//
// Build with the C# compiler that ships with Windows' .NET Framework 4.x
// (C# 5, so no newer syntax here):
//   %WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize
//     /out:claude-statusline.exe statusline.cs
// Non-ASCII characters are written as \u escapes: csc reads a source file
// without a byte order mark in the system code page.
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

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

static class StatusLine
{
    const int UPOLL = 300;    // poll interval, and minimum spacing of attempts
    const int UBOFF = 600;    // first failure backoff; doubles up to UBMAX
    const int UBMAX = 1800;
    const int GMAX = 300;     // an idle session redraws cached git this long

    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false);
    static string Home, UDIR, UFILE, U5FILE, ULOCK, UERR, UMERR, USTATE, GDIR;
    static int Pid;

    static int Main(string[] args)
    {
        try
        {
            return Run(args);
        }
        catch (Exception e)
        {
            // Out of spec: say so on the line itself rather than draw nothing.
            WriteOut("claude-statusline: " + e.GetType().Name + ": " + e.Message + "\n");
            return 1;
        }
    }

    static int Run(string[] args)
    {
        Home = Environment.GetEnvironmentVariable("USERPROFILE");
        string root = Environment.GetEnvironmentVariable("XDG_CACHE_HOME");
        if (string.IsNullOrEmpty(root)) root = Environment.GetEnvironmentVariable("LOCALAPPDATA");
        UDIR = Path.Combine(root, "claude-statusline");
        UFILE = Path.Combine(UDIR, "usage-7d.tsv");    // pct \t reset \t observed (epoch seconds)
        U5FILE = Path.Combine(UDIR, "usage-5h.tsv");   // same fields for the 5-hour window
        ULOCK = Path.Combine(UDIR, "refresh.lock");    // deleted when its holder exits, even killed
        UERR = Path.Combine(UDIR, "last-error");       // why the last poll failed
        UMERR = Path.Combine(UDIR, "merge-error");     // why the merge could not date a harness value
        USTATE = Path.Combine(UDIR, "poll.state");     // next allowed attempt (epoch) and last backoff
        GDIR = Path.Combine(UDIR, "git");
        Pid = Process.GetCurrentProcess().Id;

        if (args.Length > 0 && args[0] == "--refresh-usage") return RefreshUsage();
        return Render();
    }

    // ---- time and files ----

    static readonly DateTime Epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
    static long Now() { return (long)(DateTime.UtcNow - Epoch).TotalSeconds; }

    static long? MTime(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return null;
        return (long)(File.GetLastWriteTimeUtc(path) - Epoch).TotalSeconds;
    }

    // Write time in ticks, a cache key only: "none" when the file does not
    // exist, null when it exists but cannot be read.
    static string MTimeMark(string path)
    {
        try
        {
            if (!File.Exists(path)) return "none";
            return File.GetLastWriteTimeUtc(path).Ticks.ToString(CultureInfo.InvariantCulture);
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    // Readers share delete access: a writer replaces files by rename, which a
    // reader holding the file without it would block.
    static string ReadText(string path)
    {
        try
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read,
                                           FileShare.ReadWrite | FileShare.Delete))
            using (var sr = new StreamReader(fs, Utf8))
                return sr.ReadToEnd();
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool MoveFileEx(string from, string to, int flags);
    const int MOVEFILE_REPLACE_EXISTING = 1;

    static bool WriteAtomic(string path, string text)
    {
        string tmp = path + "." + Pid;
        try
        {
            File.WriteAllText(tmp, text, Utf8);
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
        if (MoveFileEx(tmp, path, MOVEFILE_REPLACE_EXISTING)) return true;
        try { File.Delete(tmp); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        return false;
    }

    static bool MkDirs(string path)
    {
        try { Directory.CreateDirectory(path); return true; }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    static void Delete(string path)
    {
        try { File.Delete(path); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }

    static string Stamp() { return DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture); }
    static void UFail(string msg) { MkDirs(UDIR); WriteAtomic(UERR, Stamp() + " " + msg + "\n"); }
    static void MFail(string msg) { MkDirs(UDIR); WriteAtomic(UMERR, Stamp() + " " + msg + "\n"); }

    static void WriteOut(string s)
    {
        byte[] b = Utf8.GetBytes(s);
        using (Stream o = Console.OpenStandardOutput()) o.Write(b, 0, b.Length);
    }

    // ---- processes ----

    // Full path of name.exe on PATH. Never left to CreateProcess, which looks
    // in the current directory (the session's repository) before PATH.
    static readonly Dictionary<string, string> Found = new Dictionary<string, string>();
    static string FindOnPath(string name)
    {
        string hit;
        if (Found.TryGetValue(name, out hit)) return hit;
        hit = null;
        string path = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (string dir in path.Split(';'))
        {
            if (dir.Trim().Length == 0) continue;
            try
            {
                string p = Path.Combine(dir.Trim().Trim('"'), name + ".exe");
                if (File.Exists(p)) { hit = p; break; }
            }
            catch (ArgumentException) { }
        }
        Found[name] = hit;
        return hit;
    }

    // Quotes one argument the way CommandLineToArgvW reads it back.
    static string Quote(string a)
    {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
        var sb = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in a)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') { sb.Append('\\', slashes * 2 + 1); sb.Append('"'); }
            else { sb.Append('\\', slashes); sb.Append(c); }
            slashes = 0;
        }
        sb.Append('\\', slashes * 2);
        return sb.Append('"').ToString();
    }

    static string JoinArgs(string[] argv)
    {
        var parts = new string[argv.Length];
        for (int i = 0; i < argv.Length; i++) parts[i] = Quote(argv[i]);
        return string.Join(" ", parts);
    }

    // Runs name.exe from PATH and returns its exit code, -1 when it could not
    // be started; stdout goes to output, stderr is discarded.
    static int Capture(string name, string[] argv, string stdin, out string output)
    {
        output = "";
        string exe = FindOnPath(name);
        if (exe == null) return -1;
        var psi = new ProcessStartInfo(exe, JoinArgs(argv));
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.RedirectStandardInput = stdin != null;
        psi.StandardOutputEncoding = Utf8;
        try
        {
            using (Process p = Process.Start(psi))
            {
                p.ErrorDataReceived += (s, e) => { };
                p.BeginErrorReadLine();
                if (stdin != null) { p.StandardInput.Write(stdin); p.StandardInput.Close(); }
                output = p.StandardOutput.ReadToEnd();
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (System.ComponentModel.Win32Exception) { return -1; }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb; public string lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit,
        int flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    // The DNS host name as set, case kept. System.Net.Dns would load the
    // network stack for it, about 10 ms on every render.
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetComputerNameEx(int type, StringBuilder buf, ref uint size);
    const int ComputerNameDnsHostname = 1;
    const int DETACHED_PROCESS = 0x8, CREATE_NEW_PROCESS_GROUP = 0x200;

    // Starts the background refresh inheriting no handles: an inherited copy of
    // this process's stdout would keep Claude Code waiting until it exits. It
    // runs in the cache folder, not the session's: a process whose current
    // directory is a folder keeps that folder from being deleted or renamed
    // for as long as the request takes.
    static void SpawnDetached(string exe, string arg, string cwd)
    {
        var si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        PROCESS_INFORMATION pi;
        var cmd = new StringBuilder(Quote(exe) + " " + arg);
        if (CreateProcess(exe, cmd, IntPtr.Zero, IntPtr.Zero, false, DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP,
                          IntPtr.Zero, cwd, ref si, out pi))
        {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
    }

    // ---- JSON (objects become Dictionary, arrays List, numbers double) ----

    sealed class Json
    {
        readonly string s; int i;
        Json(string text) { s = text; }

        public static object Parse(string text)
        {
            var j = new Json(text);
            j.Ws();
            object v = j.Value();
            j.Ws();
            if (j.i != j.s.Length) throw new FormatException("trailing data at " + j.i);
            return v;
        }

        void Ws() { while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++; }
        char Peek() { if (i >= s.Length) throw new FormatException("unexpected end"); return s[i]; }

        object Value()
        {
            char c = Peek();
            if (c == '{') return Obj();
            if (c == '[') return Arr();
            if (c == '"') return Str();
            if (c == 't') { Lit("true"); return true; }
            if (c == 'f') { Lit("false"); return false; }
            if (c == 'n') { Lit("null"); return null; }
            return Number();
        }

        void Lit(string w)
        {
            if (string.CompareOrdinal(s, i, w, 0, w.Length) != 0) throw new FormatException("bad literal at " + i);
            i += w.Length;
        }

        Dictionary<string, object> Obj()
        {
            var d = new Dictionary<string, object>();
            i++; Ws();
            if (Peek() == '}') { i++; return d; }
            while (true)
            {
                Ws();
                if (Peek() != '"') throw new FormatException("key expected at " + i);
                string k = Str(); Ws();
                if (Peek() != ':') throw new FormatException("':' expected at " + i);
                i++; Ws();
                d[k] = Value(); Ws();
                char c = Peek(); i++;
                if (c == '}') return d;
                if (c != ',') throw new FormatException("',' expected at " + (i - 1));
            }
        }

        List<object> Arr()
        {
            var l = new List<object>();
            i++; Ws();
            if (Peek() == ']') { i++; return l; }
            while (true)
            {
                Ws(); l.Add(Value()); Ws();
                char c = Peek(); i++;
                if (c == ']') return l;
                if (c != ',') throw new FormatException("',' expected at " + (i - 1));
            }
        }

        string Str()
        {
            var sb = new StringBuilder();
            i++;
            while (true)
            {
                char c = Peek(); i++;
                if (c == '"') return sb.ToString();
                if (c != '\\') { sb.Append(c); continue; }
                char e = Peek(); i++;
                switch (e)
                {
                    case '"': sb.Append('"'); break;
                    case '\\': sb.Append('\\'); break;
                    case '/': sb.Append('/'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'u':
                        if (i + 4 > s.Length) throw new FormatException("bad escape at " + i);
                        sb.Append((char)int.Parse(s.Substring(i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture));
                        i += 4; break;
                    default: throw new FormatException("bad escape at " + i);
                }
            }
        }

        double Number()
        {
            int st = i;
            while (i < s.Length && "+-0123456789.eE".IndexOf(s[i]) >= 0) i++;
            double v;
            if (i == st || !double.TryParse(s.Substring(st, i - st), NumberStyles.Float, CultureInfo.InvariantCulture, out v))
                throw new FormatException("bad value at " + st);
            return v;
        }
    }

    static Dictionary<string, object> Obj(object o, string key)
    {
        var d = o as Dictionary<string, object>;
        object v;
        return d != null && d.TryGetValue(key, out v) ? v as Dictionary<string, object> : null;
    }
    static object Get(object o, string key)
    {
        var d = o as Dictionary<string, object>;
        object v;
        return d != null && d.TryGetValue(key, out v) ? v : null;
    }
    static double? Num(object v) { return v is double ? (double?)(double)v : null; }
    static string Str(object v) { return v as string; }

    // ---- usage cache ----

    sealed class Win { public long Pct = -1, Reset = 0, Obs = 0; }

    static bool IsDigits(string f)
    {
        if (f.Length == 0) return false;
        foreach (char c in f) if (c < '0' || c > '9') return false;
        return true;
    }

    // A field that is not a number is reset alone: a truncated field would
    // make every comparison false and the merge could never repair that window.
    static Win ReadWin(string path)
    {
        var w = new Win();
        string t = ReadText(path);
        if (t == null) return w;
        string[] f = t.Split('\n')[0].Split('\t');
        if (f.Length > 0 && IsDigits(f[0])) w.Pct = long.Parse(f[0], CultureInfo.InvariantCulture);
        if (f.Length > 1 && IsDigits(f[1])) w.Reset = long.Parse(f[1], CultureInfo.InvariantCulture);
        if (f.Length > 2 && IsDigits(f[2])) w.Obs = long.Parse(f[2], CultureInfo.InvariantCulture);
        return w;
    }

    static bool WriteWin(string path, Win w) { return WriteAtomic(path, w.Pct + "\t" + w.Reset + "\t" + w.Obs + "\n"); }

    // "2026-12-06T10:00:00.123Z" or "...+00:00" to epoch; null for anything
    // else, another offset included: better no value than an invented reset.
    static long? EpochUtc(string s)
    {
        if (s == null) return null;
        string t = s;
        if (t.EndsWith("+00:00", StringComparison.Ordinal)) t = t.Substring(0, t.Length - 6) + "Z";
        if (!t.EndsWith("Z", StringComparison.Ordinal)) return null;
        int dot = t.IndexOf('.');
        if (dot >= 0) t = t.Substring(0, dot) + "Z";
        DateTime d;
        if (!DateTime.TryParseExact(t, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture,
                                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out d))
            return null;
        return (long)(d - Epoch).TotalSeconds;
    }

    // When the harness value was observed: the time of the transcript's last
    // real response, since the harness replaces its limits wholesale on every
    // response. Side calls, subagents and the startup prefetch leave nothing
    // in the transcript, which makes a value look older than it is: the safe
    // direction. Error and synthetic entries are not responses. Only the last
    // 1 MB is read.
    static long? TranscriptObs(string path)
    {
        byte[] buf;
        try
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read,
                                           FileShare.ReadWrite | FileShare.Delete))
            {
                long start = Math.Max(0, fs.Length - 1048576);
                fs.Seek(start, SeekOrigin.Begin);
                buf = new byte[fs.Length - start];
                int off = 0, n;
                while (off < buf.Length && (n = fs.Read(buf, off, buf.Length - off)) > 0) off += n;
            }
        }
        catch (IOException) { MFail("transcript timestamp unreadable: " + path); return null; }
        catch (UnauthorizedAccessException) { MFail("transcript timestamp unreadable: " + path); return null; }
        string[] lines = Utf8.GetString(buf).Split('\n');
        for (int k = lines.Length - 1; k >= 0; k--)
        {
            object o;
            try { o = Json.Parse(lines[k].TrimEnd('\r')); }
            catch (FormatException) { continue; }
            if (Str(Get(o, "type")) != "assistant") continue;
            if (Get(o, "isApiErrorMessage") is bool && (bool)Get(o, "isApiErrorMessage")) continue;
            if (Str(Get(Get(o, "message"), "model")) == "<synthetic>") continue;
            long? e = EpochUtc(Str(Get(o, "timestamp")));
            if (e == null) { MFail("transcript timestamp not epoch: " + path); return null; }
            return e;
        }
        return null;
    }

    // ---- poll (run as `claude-statusline.exe --refresh-usage`) ----

    static int RefreshUsage()
    {
        if (!MkDirs(UDIR)) return 1;
        FileStream lockFile;
        try
        {
            lockFile = new FileStream(ULOCK, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1,
                                      FileOptions.DeleteOnClose);
        }
        catch (IOException) { return 1; }
        catch (UnauthorizedAccessException) { return 1; }
        string tmp = Path.Combine(UDIR, ".tmp." + Pid), hdr = Path.Combine(UDIR, ".hdr." + Pid);
        try
        {
            return Poll(tmp, hdr);
        }
        finally
        {
            Delete(tmp);
            Delete(hdr);
            lockFile.Dispose();
        }
    }

    static int Poll(string tmp, string hdr)
    {
        // A reused PID can leave an old header file behind, whose Retry-After
        // this run would then read: remove it first. Also sweep leftovers of
        // runs killed before their cleanup ran: .tmp. and .hdr. files, and
        // the "<name>.<pid>" files WriteAtomic leaves when killed.
        Delete(hdr);
        try
        {
            long cutoff = Now() - 3600;
            foreach (string p in Directory.GetFiles(UDIR))
            {
                string n = Path.GetFileName(p);
                int dot = n.LastIndexOf('.');
                bool leftover = n.StartsWith(".tmp.", StringComparison.Ordinal) || n.StartsWith(".hdr.", StringComparison.Ordinal)
                    || (dot > 0 && IsDigits(n.Substring(dot + 1)));
                long? m = MTime(p);
                if (leftover && m != null && m < cutoff) Delete(p);
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }

        // A failure pushes the next allowed attempt back and the render gate
        // honors it, so a trigger that stays true cannot flood the endpoint. A
        // longer 429 Retry-After wins over the backoff (capped at 86400). The
        // gate repeats here so a direct call cannot break the spacing either.
        long nextOK = 0, lastBackoff = 0;
        string state = ReadText(USTATE);
        if (state != null)
        {
            string[] f = state.Trim().Split(' ');
            if (f.Length > 0 && IsDigits(f[0])) nextOK = long.Parse(f[0], CultureInfo.InvariantCulture);
            if (f.Length > 1 && IsDigits(f[1])) lastBackoff = long.Parse(f[1], CultureInfo.InvariantCulture);
        }
        if (Now() < nextOK) return 1;

        string token = null, fail = null;
        string credDir = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR");
        if (string.IsNullOrEmpty(credDir)) credDir = Path.Combine(Home, ".claude");
        string cred = ReadText(Path.Combine(credDir, ".credentials.json"));
        if (string.IsNullOrEmpty(cred)) fail = "credentials not readable";
        else
        {
            try { token = Str(Get(Obj(Json.Parse(cred), "claudeAiOauth"), "accessToken")); }
            catch (FormatException) { }
            if (string.IsNullOrEmpty(token)) fail = "no accessToken in credentials";
        }
        if (fail != null) return FailState(fail, hdr, lastBackoff);

        // The token goes to curl on stdin (-H @-), not in its arguments,
        // which any process can list.
        long pt = Now();   // a polled value is observed when the request is sent
        string code;
        Capture("curl", new[] { "-sS", "-o", tmp, "-D", hdr, "-w", "%{http_code}", "--max-time", "8",
                                         "-H", "@-", "-H", "Content-Type: application/json",
                                         "-H", "anthropic-beta: oauth-2025-04-20",
                                         "https://api.anthropic.com/api/oauth/usage" },
                         "Authorization: Bearer " + token + "\n", out code);
        code = code.Trim();
        if (code != "200")
            return FailState("GET /api/oauth/usage -> " + (code.Length == 0 ? "no-response" : code), hdr, lastBackoff);

        // utilization here is already 0-100 (the response headers carry 0-1). A
        // null window becomes -1, which records that it was not reported.
        Win s7, s5;
        string body = ReadText(tmp);
        object j = null;
        try { if (body != null) j = Json.Parse(body); }
        catch (FormatException) { }
        if (!(j is Dictionary<string, object>) || !ParseWin(Get(j, "seven_day"), pt, out s7) || !ParseWin(Get(j, "five_hour"), pt, out s5))
            return FailState("unexpected usage payload", hdr, lastBackoff);

        // Same rule as the render merge: the later observation wins. A render
        // may have written a harness value observed after this request was sent.
        Win w7 = ReadWin(UFILE);
        if (pt > w7.Obs) w7 = s7;
        if (!WriteWin(UFILE, w7)) return FailState("cache not writable", hdr, lastBackoff);
        Win w5 = ReadWin(U5FILE);
        if (pt > w5.Obs) w5 = s5;
        if (!WriteWin(U5FILE, w5)) return FailState("cache not writable", hdr, lastBackoff);
        Delete(UERR);
        WriteAtomic(USTATE, (Now() + UPOLL) + " 0\n");
        return 0;
    }

    static bool ParseWin(object w, long pt, out Win win)
    {
        win = new Win();
        win.Obs = pt;
        var d = w as Dictionary<string, object>;
        if (d == null) return true;
        double? u = Num(Get(d, "utilization"));
        win.Pct = u == null ? -1 : (long)Math.Floor(u.Value);
        object r = Get(d, "resets_at");
        if (r == null) return true;
        long? e = EpochUtc(r as string);
        if (e == null) return false;
        win.Reset = e.Value;
        return true;
    }

    static int FailState(string msg, string hdr, long lastBackoff)
    {
        long nb = UBOFF;
        if (lastBackoff > 0) nb = Math.Min(lastBackoff * 2, UBMAX);
        long ra = 0;
        string h = ReadText(hdr);
        if (h != null)
            foreach (string l in h.Split('\n'))
            {
                int colon = l.IndexOf(':');
                if (colon > 0 && l.Substring(0, colon).Trim().Equals("retry-after", StringComparison.OrdinalIgnoreCase))
                {
                    long v;
                    if (long.TryParse(l.Substring(colon + 1).Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out v)) ra = v;
                    break;
                }
            }
        ra = Math.Min(ra, 86400);
        long delay = Math.Max(Math.Max(nb, ra), UPOLL);
        WriteAtomic(USTATE, (Now() + delay) + " " + nb + "\n");
        UFail(msg);
        return 1;
    }

    // ---- git ----

    sealed class GitState
    {
        public string Root = "", Branch = "";
        public long Ahead, Behind, Staged, Modified, Untracked, Deleted, Added, Removed;
    }

    // The repository root is the nearest ancestor holding .git (a directory,
    // or a file in a linked worktree or submodule), found without starting
    // git: a git.exe start costs tens of milliseconds on Windows, and a
    // directory outside any repository then costs no process at all.
    static string RepoRoot(string cwd)
    {
        string dir;
        try { dir = Path.GetFullPath(cwd); }
        catch (ArgumentException) { return null; }
        catch (NotSupportedException) { return null; }
        while (dir != null)
        {
            string g = Path.Combine(dir, ".git");
            if (Directory.Exists(g) || File.Exists(g)) return dir;
            dir = Path.GetDirectoryName(dir);
        }
        return null;
    }

    // ok is false when status or diff-files failed; such a result is not cached.
    static GitState GitCompute(string cwd, out bool ok)
    {
        var g = new GitState();
        ok = true;
        string root = RepoRoot(cwd);
        if (root == null) return g;
        g.Root = root.Replace('\\', '/');
        // diff-files only has lines to count when status shows a change in the
        // working tree (second column) or an unmerged path.
        bool worktreeChanged = false;
        string st;
        if (Capture("git", new[] { "--no-optional-locks", "-C", cwd, "-c", "core.fsmonitor=false",
                                   "status", "--porcelain=v2", "--branch" }, null, out st) == 0)
        {
            foreach (string ln in st.Split('\n'))
            {
                if (ln.StartsWith("# branch.head ", StringComparison.Ordinal)) g.Branch = ln.Substring(14);
                else if (ln.StartsWith("# branch.ab ", StringComparison.Ordinal))
                {
                    string[] p = ln.Substring(12).Split(' ');
                    long a, b;
                    if (p.Length == 2 && long.TryParse(p[0].Substring(1), out a) && long.TryParse(p[1].Substring(1), out b))
                    { g.Ahead = a; g.Behind = b; }
                }
                else if ((ln.StartsWith("1 ", StringComparison.Ordinal) || ln.StartsWith("2 ", StringComparison.Ordinal)) && ln.Length >= 4)
                {
                    char x = ln[2], y = ln[3];
                    if (x != '.') g.Staged = 1;
                    if (y == 'M') g.Modified = 1;
                    if (x == 'D' || y == 'D') g.Deleted = 1;
                    if (y != '.') worktreeChanged = true;
                }
                else if (ln.StartsWith("u ", StringComparison.Ordinal)) { g.Modified = 1; worktreeChanged = true; }
                else if (ln.StartsWith("? ", StringComparison.Ordinal)) g.Untracked = 1;
            }
        }
        else { ok = false; worktreeChanged = true; }
        string b2;
        if (g.Branch.Length == 0 && Capture("git", new[] { "-C", cwd, "symbolic-ref", "--short", "HEAD" }, null, out b2) == 0)
            g.Branch = b2.Trim();
        // Never `git diff` here: even with --no-optional-locks it takes
        // index.lock and rewrites the index, colliding with git commands the
        // person runs. The plumbing diff-files does not write the index.
        if (worktreeChanged)
        {
            string nd;
            if (Capture("git", new[] { "-C", cwd, "-c", "core.fsmonitor=false", "diff-files", "--numstat" }, null, out nd) == 0)
            {
                foreach (string ln in nd.Split('\n'))
                {
                    string[] f = ln.Split('\t');
                    long a, d;
                    if (f.Length >= 2)
                    {
                        if (long.TryParse(f[0], out a)) g.Added += a;
                        if (long.TryParse(f[1], out d)) g.Removed += d;
                    }
                }
            }
            else ok = false;
        }
        return g;
    }

    // The per-session cache: an idle session redraws it as long as it was
    // computed in the same directory, from an unchanged transcript, less than
    // GMAX seconds ago. Every open session renders every few seconds, and a
    // full status in a large repository is expensive.
    static GitState GitLoad(string path, string cwd, string tmark, long t)
    {
        string text = ReadText(path);
        if (text == null) return null;
        string[] l = text.Split('\n');
        if (l.Length < 13 || l[0] != cwd || l[1] != tmark) return null;
        var n = new long[9];
        int[] idx = { 2, 5, 6, 7, 8, 9, 10, 11, 12 };
        for (int k = 0; k < idx.Length; k++)
        {
            if (!IsDigits(l[idx[k]])) return null;
            n[k] = long.Parse(l[idx[k]], CultureInfo.InvariantCulture);
        }
        if (n[0] > t || t - n[0] >= GMAX) return null;
        var g = new GitState();
        g.Root = l[3]; g.Branch = l[4]; g.Ahead = n[1]; g.Behind = n[2]; g.Staged = n[3]; g.Modified = n[4];
        g.Untracked = n[5]; g.Deleted = n[6]; g.Added = n[7]; g.Removed = n[8];
        return g;
    }

    // ---- rendering ----

    const string ESC = "\u001b";
    const string R = ESC + "[0;37m";   // the reset re-applies color 7: an uncolored piece inherits Claude Code's dim color
    const string L = ESC + "[34m", Y = ESC + "[33m", C = ESC + "[36m", M = ESC + "[35m";
    const string G = ESC + "[32m", E = ESC + "[31m";
    const string B = ESC + "[38;2;247;140;108m";   // orange #F78C6C, fixed: model
    const string P = ESC + "[38;2;255;156;172m";   // pink #ff9cac, fixed: usage

    static string Bar(long p)
    {
        string[] eighths = { "", "\u258f", "\u258e", "\u258d", "\u258c", "\u258b", "\u258a", "\u2589" };
        int u = (int)Math.Min(64, Math.Max(0, Math.Floor(p / 100.0 * 64 + 0.5)));
        int full = u / 8, rest = u % 8;
        var sb = new StringBuilder();
        sb.Append('\u2588', full);
        if (rest > 0) sb.Append(eighths[rest]);
        sb.Append(' ', 8 - full - (rest > 0 ? 1 : 0));
        return sb.ToString();
    }

    // current_usage is null before the first API call and right after
    // /compact: no value is kept apart from a measured 0.
    static string Hum(long? v)
    {
        if (v == null) return "-";
        long t = v.Value;
        if (t == 0) return "0k";
        if (t >= 1000000) return (t / 1000000.0).ToString("0.0", CultureInfo.InvariantCulture) + "M";
        if (t >= 1000) return (t / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + "k";
        return t.ToString(CultureInfo.InvariantCulture);
    }

    static string Remain(long at, long t)
    {
        long d = Math.Max(0, at - t);
        long dd = d / 86400, hh = (d % 86400) / 3600, mm = (d % 3600) / 60;
        string o = "";
        if (dd > 0) o += dd + "d";
        if (dd > 0 || hh > 0) o += hh + "h";
        return o + mm + "m";
    }

    static string Tpath;
    static long T0;
    static bool ObsDone;
    static long? ObsVal;

    // Merge one window's harness value into its cache file and return the
    // merged value. One rule: the later observation wins. Freshness is never
    // inferred from the reset time or the percentage, since a reset grant can
    // lower the value while keeping the reset time. A harness value whose
    // reset has passed is refused (reset 0 means unknown and passes). With no
    // live value in the cache the harness value is taken whatever its
    // observation time; an undated one goes in only then, as observed 0, and
    // the next dated observation replaces it.
    static Win MergeWin(string path, long hp, long hr)
    {
        Win d = ReadWin(path);
        bool live = d.Pct >= 0 && (d.Reset == 0 || d.Reset >= T0);
        if (!(hp >= 0 && (hr == 0 || hr >= T0) && (hp != d.Pct || hr != d.Reset))) return d;
        // The transcript mtime is no earlier than any entry in it, so an mtime
        // at or below the cached observation refuses the value without reading
        // the file. With no live value the observation must be recorded.
        long floor = live ? d.Obs : -1;
        long? obs = null;
        long? m = Tpath.Length > 0 ? MTime(Tpath) : null;
        if (m != null)
        {
            if (m.Value <= floor) return d;
            if (!ObsDone) { ObsVal = TranscriptObs(Tpath); ObsDone = true; }
            obs = ObsVal;
        }
        if (live && !(obs != null && obs.Value > d.Obs)) return d;
        var w = new Win();
        w.Pct = hp; w.Reset = hr; w.Obs = obs ?? 0;
        MkDirs(UDIR);
        WriteWin(path, w);
        return w;
    }

    static int Render()
    {
        string raw;
        using (Stream i = Console.OpenStandardInput())
        using (var sr = new StreamReader(i, Utf8))
            raw = sr.ReadToEnd();
        object input;
        try { input = Json.Parse(raw); }
        catch (FormatException) { input = null; }
        if (!(input is Dictionary<string, object>))
        {
            // Out of spec: say so on the line itself rather than draw invented values.
            WriteOut("claude-statusline: stdin is not session JSON\n");
            return 1;
        }

        string cwd = Str(Get(Obj(input, "workspace"), "current_dir"));
        if (string.IsNullOrEmpty(cwd)) cwd = Str(Get(input, "cwd"));
        if (string.IsNullOrEmpty(cwd)) cwd = Home;
        string model = Str(Get(Obj(input, "model"), "display_name")) ?? "?";
        var ctx = Obj(input, "context_window");
        long ctxp = (long)Math.Floor(Num(Get(ctx, "used_percentage")) ?? 0);
        var usage = Obj(ctx, "current_usage");
        double? crd = Num(Get(usage, "cache_read_input_tokens")), cwr = Num(Get(usage, "cache_creation_input_tokens"));
        long? cread = crd == null ? null : (long?)(long)crd.Value;    // null: no value yet
        long? cwrite = cwr == null ? null : (long?)(long)cwr.Value;
        // The tokens behind used_percentage, by Claude Code's own formula; a
        // missing part leaves no value rather than a smaller sum.
        double? cin = Num(Get(usage, "input_tokens"));
        long? cused = null;
        if (cin != null && cread != null && cwrite != null) cused = (long)cin.Value + cread.Value + cwrite.Value;
        var rl = Obj(input, "rate_limits");
        long r7, r7r, r5, r5r;
        Harness(Obj(rl, "seven_day"), out r7, out r7r);
        Harness(Obj(rl, "five_hour"), out r5, out r5r);
        string effort = Str(Get(Obj(input, "effort"), "level"));
        long cexp = (long)Math.Floor(Num(Get(Obj(input, "prompt_cache"), "expires_at")) ?? 0);
        Tpath = Str(Get(input, "transcript_path")) ?? "";

        // display_name carries "(1M context)" whenever model.id has the [1m]
        // tag, which comes and goes between sessions on the same window size.
        foreach (string tag in new[] { " (1M context)", " (2M context)" })
            if (model.EndsWith(tag, StringComparison.Ordinal)) model = model.Substring(0, model.Length - tag.Length);
        if (!string.IsNullOrEmpty(effort)) model += " " + effort;

        // ---- git, through the per-session cache ----
        T0 = Now();
        string gfile = "", tmark = "";
        if (Tpath.Length > 0)
        {
            string mk = MTimeMark(Tpath);
            if (mk != null)
            {
                tmark = mk;
                string b = Path.GetFileName(Tpath);
                if (b.EndsWith(".jsonl", StringComparison.Ordinal)) b = b.Substring(0, b.Length - 6);
                gfile = Path.Combine(GDIR, b);
            }
        }
        GitState git = gfile.Length > 0 ? GitLoad(gfile, cwd, tmark, T0) : null;
        if (git == null)
        {
            bool ok;
            git = GitCompute(cwd, out ok);
            if (gfile.Length > 0 && ok)
            {
                // Only a session's first write sweeps records unused for a day;
                // a live session rewrites its own every GMAX.
                if (!File.Exists(gfile) && MkDirs(GDIR))
                {
                    try
                    {
                        foreach (string p in Directory.GetFiles(GDIR))
                        {
                            long? m = MTime(p);
                            if (m != null && m < Now() - 86400) Delete(p);
                        }
                    }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
                WriteAtomic(gfile, string.Join("\n", new[] {
                    cwd, tmark, T0.ToString(CultureInfo.InvariantCulture), git.Root, git.Branch,
                    git.Ahead.ToString(CultureInfo.InvariantCulture), git.Behind.ToString(CultureInfo.InvariantCulture),
                    git.Staged.ToString(CultureInfo.InvariantCulture), git.Modified.ToString(CultureInfo.InvariantCulture),
                    git.Untracked.ToString(CultureInfo.InvariantCulture), git.Deleted.ToString(CultureInfo.InvariantCulture),
                    git.Added.ToString(CultureInfo.InvariantCulture), git.Removed.ToString(CultureInfo.InvariantCulture) }) + "\n");
            }
        }

        // ---- directory: repo root name + path inside it, last three segments ----
        // Shown with / as on macOS. Windows paths compare without case.
        string cwdN = cwd.Replace('\\', '/').TrimEnd('/'), homeN = (Home ?? "").Replace('\\', '/').TrimEnd('/');
        string disp;
        if (git.Root.Length > 0)
        {
            string rootN = git.Root.TrimEnd('/');
            string rel = cwdN.StartsWith(rootN, StringComparison.OrdinalIgnoreCase) ? cwdN.Substring(rootN.Length) : "";
            int slash = rootN.LastIndexOf('/');
            disp = (slash >= 0 ? rootN.Substring(slash + 1) : rootN) + rel;
        }
        else if (homeN.Length > 0 && cwdN.Equals(homeN, StringComparison.OrdinalIgnoreCase)) disp = "~";
        else if (homeN.Length > 0 && cwdN.StartsWith(homeN + "/", StringComparison.OrdinalIgnoreCase)) disp = "~" + cwdN.Substring(homeN.Length);
        else disp = cwdN;
        string[] segs = disp.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        if (segs.Length > 3) disp = segs[segs.Length - 3] + "/" + segs[segs.Length - 2] + "/" + segs[segs.Length - 1];

        // ---- line 1 ----
        // A failed hostname leaves the host out rather than inventing a machine
        // name: the line is there to say which context this is.
        string host = "";
        var hb = new StringBuilder(256);
        uint hlen = (uint)hb.Capacity;
        if (GetComputerNameEx(ComputerNameDnsHostname, hb, ref hlen)) host = hb.ToString().Split('.')[0];
        string user = Environment.UserName ?? "";
        string l1 = Y + user + (host.Length > 0 ? "@" + host : "") + R + " in " + C + disp + R;
        if (git.Branch.Length > 0)
        {
            l1 += " on " + M + "\uf418 " + git.Branch + R;
            string grp = "";
            if (git.Staged == 1) grp += "+";
            if (git.Modified == 1) grp += "!";
            if (git.Untracked == 1) grp += "?";
            if (git.Deleted == 1) grp += "\u2718";
            if (git.Ahead > 0) grp += "\u21e1" + git.Ahead;
            if (git.Behind > 0) grp += "\u21e3" + git.Behind;
            if (grp.Length > 0) l1 += " " + M + grp + R;
            if (git.Added > 0) l1 += " " + G + "+" + git.Added + R;
            if (git.Removed > 0) l1 += " " + E + "-" + git.Removed + R;
        }

        // ---- line 2 ----
        string l2 = B + model + R + " at " + L + Bar(ctxp) + " " + ctxp + "% (" + Hum(cused) + ")" + R;
        T0 = Now();
        string ccd = "";
        if (cexp > 0)
        {
            long left = cexp - T0;
            string s = left <= 0 ? "expired" : left < 60 ? left + "s" : Remain(cexp, T0);
            ccd = ESC + "[0m (" + s + ")" + R;   // uncolored: Claude Code draws it in its dim color
        }
        l2 += " caching " + G + "\u2193" + Hum(cread) + R + " " + E + "\u2191" + Hum(cwrite) + R + ccd;

        if ((r7 >= 0 || r5 >= 0) && Tpath.Length == 0) MFail("rate_limits without transcript_path");
        Win d5 = MergeWin(U5FILE, r5, r5r);
        Win d7 = MergeWin(UFILE, r7, r7r);

        // Poll only when the cache has stood still for UPOLL seconds or a reset
        // time has passed. The write time is the last change of the value, an
        // approximation of idleness: it also fires during light activity when
        // the value holds for five minutes, which costs only the base interval.
        // poll.state, left by the refresh whether it succeeded or failed, holds
        // back any attempt before its time, so a trigger condition with a hole
        // in it still cannot exceed that rate.
        long? um = MTime(UFILE);
        long uage = um == null ? 999999 : Now() - um.Value;
        bool need = uage > UPOLL;
        if (d7.Reset > 0 && T0 > d7.Reset) need = true;
        if (d5.Pct >= 0 && d5.Reset > 0 && T0 > d5.Reset) need = true;
        if (need)
        {
            string st = ReadText(USTATE);
            long nok;
            if (st != null && long.TryParse(st.Trim().Split(' ')[0], NumberStyles.None, CultureInfo.InvariantCulture, out nok) && T0 < nok)
                need = false;
        }
        if (need && MkDirs(UDIR)) SpawnDetached(System.Reflection.Assembly.GetEntryAssembly().Location, "--refresh-usage", UDIR);

        // The 5-hour window shows only until its reset: an account that stops
        // reporting it then loses the stale value on its own. The 7-day window
        // keeps its last value, with (0m), until the poll that the passed reset
        // triggers.
        string use = "";
        if (d5.Pct >= 0 && d5.Reset > 0 && d5.Reset >= T0) use = Bar(d5.Pct) + " " + d5.Pct + "% (" + Remain(d5.Reset, T0) + ")";
        if (d7.Pct >= 0)
        {
            string cd7 = d7.Reset > 0 ? " (" + Remain(d7.Reset, T0) + ")" : "";
            use += (use.Length > 0 ? " " : "") + Bar(d7.Pct) + " " + d7.Pct + "%" + cd7;
        }
        if (use.Length > 0) l2 += " using " + P + use + R;

        WriteOut(l1 + "\n" + l2 + "\n");
        return 0;
    }

    static void Harness(Dictionary<string, object> w, out long pct, out long reset)
    {
        pct = -1; reset = 0;
        if (w == null) return;
        double? p = Num(Get(w, "used_percentage"));
        if (p == null) return;
        pct = (long)Math.Floor(p.Value);
        reset = (long)(Num(Get(w, "resets_at")) ?? 0);
    }
}
