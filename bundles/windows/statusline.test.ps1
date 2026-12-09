# Tests for statusline.cs. Compiles it into a temporary folder and runs it
# there with its own cache (XDG_CACHE_HOME), credentials (CLAUDE_CONFIG_DIR),
# git repository and transcript, and a curl.exe stand-in placed first on PATH,
# so the real cache, credentials and network are never touched.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File statusline.test.ps1
#
# Runs on Windows PowerShell 5.1 and PowerShell 7. Prints one line per failure
# and a summary; exits non-zero on any failure.
$ErrorActionPreference = 'Continue'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$T = Join-Path ([IO.Path]::GetTempPath()) ('statusline-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$Utf8 = New-Object Text.UTF8Encoding $false
$script:Pass = 0; $script:Fail = 0

function Check([string]$Name, [bool]$Ok) {
  if ($Ok) { $script:Pass++ } else { $script:Fail++; Write-Output "FAIL $Name" }
}
function Strip([string]$s) { $s -replace "$([char]27)\[[0-9;]*m", '' }
function Now { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
function Write-Text([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $Utf8) }
function Read-Text([string]$Path) { if (Test-Path $Path) { [IO.File]::ReadAllText($Path) } else { $null } }
function Field([string]$Path, [int]$I) { $t = Read-Text $Path; if ($t) { $t.Split("`n")[0].Split("`t")[$I] } else { $null } }
function Invoke-Git { & git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false @args 2>$null | Out-Null }

try {
  New-Item -ItemType Directory -Force "$T\bin", "$T\cache", "$T\cfg", "$T\repo" | Out-Null
  $Bin = "$T\claude-statusline.exe"
  & $Csc /nologo /optimize "/out:$Bin" "$Here\statusline.cs" | Out-Null
  if (-not (Test-Path $Bin)) { Write-Output 'FAIL compile'; exit 1 }

  # curl.exe stand-in: records its arguments and stdin, writes payload to -o
  # and headers to -D, and prints the code file. Control files sit one folder up.
  Write-Text "$T\curlstub.cs" @'
using System; using System.IO;
static class Stub { static int Main(string[] a) {
  string d = Path.GetDirectoryName(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\'));
  File.WriteAllLines(Path.Combine(d, "curl-args"), a);
  File.WriteAllText(Path.Combine(d, "curl-stdin"), Console.In.ReadToEnd());
  if (File.Exists(Path.Combine(d, "slow"))) System.Threading.Thread.Sleep(3000);
  string o = null, h = null;
  for (int i = 0; i < a.Length - 1; i++) { if (a[i] == "-o") o = a[i + 1]; if (a[i] == "-D") h = a[i + 1]; }
  string p = Path.Combine(d, "payload"), hd = Path.Combine(d, "headers");
  if (o != null && File.Exists(p)) File.Copy(p, o, true);
  if (h != null) { if (File.Exists(hd)) File.Copy(hd, h, true); else File.WriteAllText(h, ""); }
  Console.Write(File.ReadAllText(Path.Combine(d, "code")));
  return 0; } }
'@
  & $Csc /nologo "/out:$T\bin\curl.exe" "$T\curlstub.cs" | Out-Null

  Push-Location "$T\repo"
  Invoke-Git init -q -b main
  Invoke-Git commit -q --allow-empty -m init
  Write-Text "$T\repo\tracked.txt" "x`n"
  Invoke-Git add tracked.txt
  Invoke-Git commit -q -m tracked
  Pop-Location

  $TR = "$T\session-1.jsonl"
  function Transcript-Now([long]$At = (Now)) {
    $ts = [DateTimeOffset]::FromUnixTimeSeconds($At).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.000Z')
    Write-Text $TR ('{"type":"assistant","timestamp":"' + $ts + '","message":{"model":"claude-test"}}' + "`n")
  }
  Transcript-Now

  $UD = "$T\cache\claude-statusline"
  function Reset-Cache { Remove-Item -Recurse -Force $UD -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force $UD | Out-Null }
  # Blocks the background poll a render may start, so renders stay offline.
  function Block-Poll { Write-Text "$UD\poll.state" ("$((Now) + 100000) 0`n") }

  function Invoke-SL([string]$Stdin, [string]$Arg = '', [string]$Dir = '') {
    $psi = New-Object Diagnostics.ProcessStartInfo $Bin, $Arg
    if ($Dir) { $psi.WorkingDirectory = $Dir }
    $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = $Utf8
    $psi.EnvironmentVariables['XDG_CACHE_HOME'] = "$T\cache"
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = "$T\cfg"
    $psi.EnvironmentVariables['PATH'] = "$T\bin;" + $env:PATH
    $p = [Diagnostics.Process]::Start($psi)
    $bytes = $Utf8.GetBytes($Stdin)
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEnd(); $null = $p.StandardError.ReadToEnd(); $p.WaitForExit()
    $script:Rc = $p.ExitCode
    Strip $out
  }
  function Line([string]$Out, [int]$N) { ($Out -split "`n")[$N - 1] }
  function Refresh { $null = Invoke-SL '' '--refresh-usage' }

  # Input: session JSON for the sandbox repo. $S and $F are percents or $null.
  function New-Input($S, $F) {
    $n = Now
    $o = [ordered]@{
      cwd = "$T\repo"; workspace = @{ current_dir = "$T\repo" }; transcript_path = $TR
      model = @{ display_name = 'Opus 5.5 (1M context)' }; effort = @{ level = 'high' }
      context_window = @{ used_percentage = 12.5; current_usage = [ordered]@{ input_tokens = 2000; cache_read_input_tokens = 120000; cache_creation_input_tokens = 3000 } }
      prompt_cache = @{ expires_at = $n + 1790 }
    }
    if ($S -ne $null -or $F -ne $null) {
      $rl = @{}
      if ($S -ne $null) { $rl.seven_day = @{ used_percentage = $S; resets_at = $n + 2 * 86400 + 5400 } }
      if ($F -ne $null) { $rl.five_hour = @{ used_percentage = $F; resets_at = $n + 3 * 3600 + 1200 } }
      $o.rate_limits = $rl
    }
    $o | ConvertTo-Json -Depth 6 -Compress
  }

  # --- render ---
  Reset-Cache; Block-Poll
  $out = Invoke-SL (New-Input $null $null)
  $l1 = Line $out 1; $l2 = Line $out 2
  Check 'line 1 names the repo and branch' ($l1 -match (' in repo on ' + [char]0xf418 + ' main$'))
  Check 'model drops the context tag and adds effort' ($l2 -match '^Opus 5\.5 high at ')
  Check 'context percent is floored' ($l2 -match ' 12% \(')
  Check 'context tokens follow the percent' ($l2 -match ' 12% \(125\.0k\) caching')
  Check 'cache tokens are shortened' ($l2 -match "$([char]0x2193)120\.0k $([char]0x2191)3\.0k \(29m\)")
  Check 'no rate_limits and no cache: no usage' ($l2 -notmatch 'using')

  Reset-Cache; Block-Poll
  $in = (New-Input $null $null) -replace '"current_usage":\{[^}]*\}', '"current_usage":null'
  $l2 = Line (Invoke-SL $in) 2
  Check 'no current_usage: no token values' ($l2 -match " 12% \(-\) caching $([char]0x2193)- $([char]0x2191)-")
  $in = (New-Input $null $null) -replace '"input_tokens":2000,', ''
  $l2 = Line (Invoke-SL $in) 2
  Check 'a missing token part leaves no context tokens' ($l2 -match " 12% \(-\) caching $([char]0x2193)120\.0k")

  Reset-Cache; Block-Poll
  $l2 = Line (Invoke-SL (New-Input 41 $null)) 2
  Check '7-day value is drawn with its reset' ($l2 -match 'using .* 41% \(2d1h[0-9]+m\)$')
  Check 'no 5-hour value: one window only' ($l2 -notmatch '%.*%.*%.*%')
  Check '7-day value reached the cache' ((Field "$UD\usage-7d.tsv" 0) -eq '41')

  Reset-Cache; Block-Poll
  $l2 = Line (Invoke-SL (New-Input 41 12)) 2
  Check '5-hour window comes first, then 7-day' ($l2 -match 'using .* 12% \(3h[0-9]+m\) .* 41% \(2d')
  Check '5-hour value reached its cache' ((Field "$UD\usage-5h.tsv" 0) -eq '12')

  Reset-Cache; Block-Poll
  Write-Text "$UD\usage-5h.tsv" ("30`t$((Now) - 60)`t1`n")
  $l2 = Line (Invoke-SL (New-Input 41 $null)) 2
  Check 'expired 5-hour value is hidden' ($l2 -notmatch ' 30% ')
  Check '7-day value still drawn' ($l2 -match ' 41% ')

  Reset-Cache; Block-Poll
  Write-Text "$UD\usage-7d.tsv" ("20`t$((Now) + 86400)`t$((Now) + 10000)`n")
  $l2 = Line (Invoke-SL (New-Input 41 $null)) 2
  Check 'older harness value does not replace a newer cache' ($l2 -match ' 20% ')

  Reset-Cache; Block-Poll
  Write-Text "$UD\usage-7d.tsv" ("20`t$((Now) + 86400)`t1`n")
  $l2 = Line (Invoke-SL (New-Input 41 $null)) 2
  Check 'newer harness value replaces the cache' ($l2 -match ' 41% ')
  Check 'the cache records the transcript time' ([long](Field "$UD\usage-7d.tsv" 2) -gt 1)

  # Transcript written after the cache but whose last response is older: the
  # file time passes the quick check, the entry time refuses the value.
  Reset-Cache; Block-Poll
  Transcript-Now ((Now) - 1000)
  Write-Text "$UD\usage-7d.tsv" ("20`t$((Now) + 86400)`t$((Now) - 50)`n")
  $l2 = Line (Invoke-SL (New-Input 41 $null)) 2
  Check 'harness value older than the cache by entry time is refused' ($l2 -match ' 20% ')
  Transcript-Now

  # --- git cache for idle sessions ---
  Reset-Cache; Block-Poll
  $l1 = Line (Invoke-SL (New-Input $null $null)) 1
  Check 'clean tree has no flags' ($l1 -notmatch '\?')
  Write-Text "$T\repo\untracked.txt" "new`n"
  $l1 = Line (Invoke-SL (New-Input $null $null)) 1
  Check 'unchanged transcript: cached git result is redrawn' ($l1 -notmatch '\?')
  Start-Sleep -Milliseconds 1100; Transcript-Now
  $l1 = Line (Invoke-SL (New-Input $null $null)) 1
  Check 'changed transcript: git runs again' ($l1 -match 'main \?')
  Remove-Item "$T\repo\untracked.txt"

  # --- poll ---
  Write-Text "$T\cfg\.credentials.json" '{"claudeAiOauth":{"accessToken":"tok-123"}}'
  function Iso([long]$At) { [DateTimeOffset]::FromUnixTimeSeconds($At).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.000000+00:00') }
  $n = Now
  Write-Text "$T\payload" ('{"five_hour":{"utilization":23.6,"resets_at":"' + (Iso ($n + 7200)) + '"},"seven_day":{"utilization":47.2,"resets_at":"' + (Iso ($n + 86400)) + '"}}')
  Write-Text "$T\code" '200'; Write-Text "$T\headers" ''

  Reset-Cache
  Refresh
  Check 'poll sends the token on stdin' ((Read-Text "$T\curl-stdin") -match 'Authorization: Bearer tok-123')
  Check "the token is not in curl's arguments" ((Read-Text "$T\curl-args") -notmatch 'tok-123')
  Check 'poll writes the 7-day window' ((Field "$UD\usage-7d.tsv" 0) -eq '47')
  Check 'poll writes the 5-hour window' ((Field "$UD\usage-5h.tsv" 0) -eq '23')
  Check 'poll converts the reset time' ((Field "$UD\usage-5h.tsv" 1) -eq [string]($n + 7200))
  Check 'successful poll leaves no error' (-not (Test-Path "$UD\last-error"))
  Check 'next poll is UPOLL away' ([long]((Read-Text "$UD\poll.state").Split(' ')[0]) -ge $n + 299)

  # A poll reporting no 5-hour window clears a 5-hour value observed before it.
  Reset-Cache
  Write-Text "$UD\usage-5h.tsv" ("30`t$($n + 3600)`t$($n - 100)`n")
  Write-Text "$T\payload" ('{"five_hour":null,"seven_day":{"utilization":47,"resets_at":"' + (Iso ($n + 86400)) + '"}}')
  Refresh
  Check 'poll without five_hour records it as absent' ((Field "$UD\usage-5h.tsv" 0) -eq '-1')
  Block-Poll
  $l2 = Line (Invoke-SL (New-Input $null $null)) 2
  Check 'absent 5-hour window is not drawn' ($l2 -notmatch ' 30% ')
  Check 'polled 7-day value is drawn' ($l2 -match ' 47% ')

  # Render-side triggers: a passed 5-hour reset starts a poll even when the
  # cache is fresh; a fresh cache with nothing passed does not.
  function Wait-Curl { for ($i = 0; $i -lt 50; $i++) { if ((Read-Text "$T\curl-args")) { return $true }; Start-Sleep -Milliseconds 100 }; $false }
  Reset-Cache; Write-Text "$T\curl-args" ''
  Write-Text "$UD\usage-7d.tsv" ("47`t$($n + 86400)`t$n`n")
  Write-Text "$UD\usage-5h.tsv" ("30`t$((Now) - 10)`t$n`n")
  $null = Invoke-SL (New-Input $null $null)
  Check 'passed 5-hour reset starts a poll' (Wait-Curl)
  Start-Sleep -Milliseconds 500
  Reset-Cache; Write-Text "$T\curl-args" ''
  Write-Text "$UD\usage-7d.tsv" ("47`t$($n + 86400)`t$n`n")
  $null = Invoke-SL (New-Input $null $null)
  Start-Sleep -Seconds 1
  Check 'fresh cache starts no poll' (-not (Read-Text "$T\curl-args"))

  # The background poll leaves the session's directory: a process whose
  # current directory is a folder keeps it from being renamed or deleted.
  # Rendered from inside the repository, as Claude Code runs it, with a curl
  # that takes a while.
  Reset-Cache; Write-Text "$T\curl-args" ''; Write-Text "$T\slow" ''
  Write-Text "$UD\usage-7d.tsv" ("47`t$($n + 86400)`t$n`n")
  Write-Text "$UD\usage-5h.tsv" ("30`t$((Now) - 10)`t$n`n")
  $null = Invoke-SL (New-Input $null $null) '' "$T\repo"
  $null = Wait-Curl
  $moved = $true
  try { Rename-Item "$T\repo" "$T\repo-moved" -ErrorAction Stop } catch { $moved = $false }
  Check "background poll does not hold the session's directory" $moved
  if ($moved) { Rename-Item "$T\repo-moved" "$T\repo" }
  Remove-Item "$T\slow"; Start-Sleep -Seconds 3

  # A value observed after the request was sent is kept.
  Reset-Cache
  Write-Text "$UD\usage-7d.tsv" ("55`t$($n + 86400)`t$($n + 100000)`n")
  Refresh
  Check 'poll does not replace a later observation' ((Field "$UD\usage-7d.tsv" 0) -eq '55')

  # 429 with Retry-After: the next attempt waits at least that long.
  Reset-Cache
  Write-Text "$T\code" '429'; Write-Text "$T\headers" "HTTP/2 429`r`nretry-after: 4000`r`n`r`n"
  Refresh
  Check '429 records the reason' ((Read-Text "$UD\last-error") -match '429')
  Check 'Retry-After sets the next attempt' ([long]((Read-Text "$UD\poll.state").Split(' ')[0]) -ge (Now) + 3990)
  Write-Text "$T\curl-args" ''
  Refresh
  Check 'a poll before its time does not call the endpoint' (-not (Read-Text "$T\curl-args"))

  # No credentials: the reason is recorded and the backoff starts.
  Reset-Cache; Remove-Item "$T\cfg\.credentials.json"
  Refresh
  Check 'unreadable credentials are recorded' ((Read-Text "$UD\last-error") -match 'credentials not readable')
  Check 'failure backs off at least UBOFF' ([long]((Read-Text "$UD\poll.state").Split(' ')[0]) -ge (Now) + 590)

  # --- input out of spec ---
  $out = Invoke-SL 'not json'
  Check 'input that is not JSON exits non-zero' ($script:Rc -ne 0)
  Check 'input that is not JSON says so on the line' ($out -match 'not session JSON')
}
finally {
  Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
}

Write-Output "$($script:Pass) passed, $($script:Fail) failed"
if ($script:Fail -ne 0) { exit 1 }
