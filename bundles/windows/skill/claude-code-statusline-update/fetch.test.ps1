# Tests for fetch.ps1 against a stand-in for GitHub's release API, on Windows PowerShell 5.1:
#   powershell -NoProfile -ExecutionPolicy Bypass -File fetch.test.ps1
# Keep it ASCII, as fetch.ps1.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
$fetch = Join-Path $PSScriptRoot 'fetch.ps1'
$Top = 'claude-code-statusline-windows'
$script:passed = 0; $script:failed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; Write-Output "ok   $Name" } else { $script:failed++; Write-Output "FAIL $Name $Detail" }
}

# Serves $state.release with $state.status at /release and $state.asset at /asset, counting asset
# downloads in $state.downloads. The answers stay in memory: a file the test has just written can
# be held open by a virus scan when the server reads it.
$root = Join-Path ([IO.Path]::GetTempPath()) ("statusline-fetch-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $root | Out-Null
$state = [hashtable]::Synchronized(@{ status = 200; release = (New-Object byte[] 0); asset = (New-Object byte[] 0); downloads = 0 })
$listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0)
$listener.Start()
$base = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
$server = [powershell]::Create()
$null = $server.AddScript({
    param($l, $st)
    while ($true) {
        $c = $l.AcceptTcpClient()
        try {
            $s = $c.GetStream(); $r = New-Object IO.StreamReader($s)
            $path = ($r.ReadLine() -split ' ')[1]
            while ($r.ReadLine()) { }
            if ($path -eq '/release') { $code = $st.status; $body = $st.release }
            elseif ($path -eq '/asset') { $st.downloads++; $code = 200; $body = $st.asset }
            else { $code = 404; $body = New-Object byte[] 0 }
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $code X`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
            $s.Write($head, 0, $head.Length); $s.Write($body, 0, $body.Length); $s.Flush()
            # Close only after the client has read the answer and closed its end: closing at once
            # can reset the connection while the answer is still on its way.
            $c.Client.Shutdown([Net.Sockets.SocketShutdown]::Send)
            $c.Client.ReceiveTimeout = 5000
            $buf = New-Object byte[] 1024
            try { while ($s.Read($buf, 0, $buf.Length) -gt 0) { } } catch { }
        } finally { $c.Close() }
    }
}).AddArgument($listener).AddArgument($state)
$null = $server.BeginInvoke()

function Get-Hex([byte[]]$Data) {
    $sha = [Security.Cryptography.SHA256]::Create()
    return ([BitConverter]::ToString($sha.ComputeHash($Data)) -replace '-', '').ToLowerInvariant()
}

# A release zip: build.json with that id ($null for none, $Stamp for raw text).
function New-Zip([object]$Build = 'b-new', [string]$Folder = $Top, [string]$Stamp = '') {
    $ms = New-Object IO.MemoryStream
    $z = New-Object IO.Compression.ZipArchive ($ms, [IO.Compression.ZipArchiveMode]::Create, $true)
    $files = [ordered]@{}
    $files["$Folder/CHANGELOG.md"] = "## 2026-12-20`n"
    if ($Stamp) { $files["$Folder/build.json"] = $Stamp }
    elseif ($null -ne $Build) { $files["$Folder/build.json"] = '{"id": "' + $Build + '"}' }
    foreach ($k in $files.Keys) {
        $w = New-Object IO.StreamWriter ($z.CreateEntry($k).Open()); $w.Write($files[$k]); $w.Dispose()
    }
    $z.Dispose()
    return , $ms.ToArray()
}

function Set-Release([int]$Status, [string]$Body) {
    $state.status = $Status; $state.release = [Text.Encoding]::UTF8.GetBytes($Body)
}

function Publish([string]$Tag = '2026-12-20', [byte[]]$Data = $null, [object]$Digest = $null, [string]$Name = "$Top.zip", [bool]$Url = $true) {
    if ($null -eq $Data) { $Data = New-Zip }
    $state.asset = $Data
    $d = if ($null -eq $Digest) { 'sha256:' + (Get-Hex $Data) } else { $Digest }
    $asset = '{"name": "' + $Name + '", "digest": "' + $d + '"' + $(if ($Url) { ', "browser_download_url": "' + "$base/asset" + '"' } else { '' }) + '}'
    Set-Release 200 ('{"tag_name": "' + $Tag + '", "assets": [{"name": "other.zip"}, ' + $asset + ']}')
}

# The installer's record: CHANGELOG.md with that newest date ($null: no file), and build.json
# with that text ($null: no file).
function Set-Record([object]$Date, [object]$BuildText) {
    $d = Join-Path $script:userHome '.claude\statusline'
    New-Item -ItemType Directory -Force $d | Out-Null
    foreach ($f in 'CHANGELOG.md', 'build.json') { Remove-Item -LiteralPath (Join-Path $d $f) -ErrorAction SilentlyContinue }
    if ($null -ne $Date) { [IO.File]::WriteAllText((Join-Path $d 'CHANGELOG.md'), "# Changes`n`n## $Date`n`n- x`n`n## 2026-12-01`n") }
    if ($null -ne $BuildText) { [IO.File]::WriteAllText((Join-Path $d 'build.json'), $BuildText) }
}

function Reset-Case {
    $script:userHome = Join-Path $root ("home-" + [guid]::NewGuid().ToString('N'))
    $script:tmp = Join-Path $root ("tmp-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $script:userHome, $script:tmp | Out-Null
    $state.downloads = 0
    Set-Record '2026-12-11' '{"id": "b-old"}'
}

function Downloads { $state.downloads }

function Run-Fetch([string]$Api = "$base/release") {
    $saved = $env:USERPROFILE, $env:TMP, $env:TEMP, $env:CLAUDE_STATUSLINE_UPDATE_API
    $env:USERPROFILE = $script:userHome; $env:TMP = $script:tmp; $env:TEMP = $script:tmp; $env:CLAUDE_STATUSLINE_UPDATE_API = $Api
    try { $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $fetch 2>&1) } finally { $env:USERPROFILE, $env:TMP, $env:TEMP, $env:CLAUDE_STATUSLINE_UPDATE_API = $saved }
    $text = ($out -join "`n")
    return @{ code = $LASTEXITCODE; out = $text; last = $(if ($out.Count) { "$($out[-1])" } else { '' }) }
}

function Left-Nothing { @(Get-ChildItem -LiteralPath $script:tmp -Force).Count -eq 0 }

function Check-Failed([string]$Name, $r, [string[]]$Words) {
    $ok = ($r.code -eq 1) -and $r.last.StartsWith('FAILED: ') -and (Left-Nothing)
    foreach ($w in $Words) { $ok = $ok -and $r.last.Contains($w) }
    Check $Name $ok $r.out
}

try {
    Reset-Case; Publish
    $r = Run-Fetch
    $bundle = if ($r.last.StartsWith('NEW: ')) { $r.last.Substring(5) } else { '' }
    $temp = @($r.out -split "`n" | Where-Object { $_.StartsWith('TEMP: ') } | ForEach-Object { $_.Substring(6) })
    Check 'a different build is new' (($r.code -eq 0) -and $bundle -and $r.out.Contains("INSTALLED: 2026-12-11`nRELEASE: 2026-12-20`n")) $r.out
    Check 'the new release is left unzipped in TEMP' ($bundle -and (Split-Path $bundle -Leaf) -eq $Top -and ($temp -join '|') -eq (Split-Path $bundle) -and (Split-Path (Split-Path $bundle)) -eq $script:tmp -and [IO.File]::ReadAllText((Join-Path $bundle 'CHANGELOG.md')) -eq "## 2026-12-20`n" -and -not (Test-Path (Join-Path (Split-Path $bundle) "$Top.zip"))) $r.out

    Reset-Case; Publish -Data (New-Zip 'b-old')
    $r = Run-Fetch
    Check 'the installed build is current and leaves nothing' (($r.code -eq 0) -and $r.last -eq 'CURRENT: release 2026-12-20 is what is installed' -and -not $r.out.Contains('TEMP: ') -and (Left-Nothing)) $r.out

    Reset-Case; Publish -Tag '2026-12-11'
    $r = Run-Fetch
    Check 'a same-day re-release is new' (($r.code -eq 0) -and $r.last.StartsWith('NEW: ')) $r.out

    Reset-Case; Set-Record '2026-12-21' '{"id": "b-old"}'; Publish
    $r = Run-Fetch
    Check 'an install newer than the release downloads nothing' (($r.code -eq 0) -and $r.last -eq 'CURRENT: the installed bundle 2026-12-21 is newer than the latest release 2026-12-20' -and (Downloads) -eq 0 -and (Left-Nothing)) $r.out

    Reset-Case; Publish -Tag '2026-12-11' -Data (New-Zip $null)
    $r = Run-Fetch
    Check 'a release from before build ids with the same date is current' (($r.code -eq 0) -and $r.last -eq 'CURRENT: release 2026-12-11 is what is installed' -and (Left-Nothing)) $r.out
    Reset-Case; Publish -Tag '2026-12-12' -Data (New-Zip $null)
    $r = Run-Fetch
    Check 'a release from before build ids with a later date is new' (($r.code -eq 0) -and $r.last.StartsWith('NEW: ')) $r.out

    Reset-Case; Publish -Digest ('sha256:' + ('0' * 64))
    Check-Failed 'a digest that does not match installs nothing' (Run-Fetch) @('has SHA-256', ('GitHub published ' + ('0' * 64)), 'nothing was unzipped')
    Reset-Case; Publish -Digest ''
    $r = Run-Fetch
    Check-Failed 'no digest fails' $r @("GitHub gave no SHA-256 for $Top.zip of release 2026-12-20")
    Check 'no digest downloads nothing' ((Downloads) -eq 0)
    Reset-Case; Publish -Url $false
    Check-Failed 'no download address fails' (Run-Fetch) @('GitHub gave no download address')
    Reset-Case; Publish -Name 'claude-code-statusline-macos.zip'
    Check-Failed 'no asset for this OS fails' (Run-Fetch) @("release 2026-12-20 has no $Top.zip")
    Reset-Case; Publish -Tag 'v1.0'
    Check-Failed 'a tag that is not a date fails' (Run-Fetch) @("the latest release's tag 'v1.0' is not a date")
    Reset-Case; Set-Release 403 '{"message": "API rate limit exceeded"}'
    Check-Failed 'an error from GitHub fails with its code' (Run-Fetch) @('GitHub answered 403', 'API rate limit exceeded')
    Reset-Case; Set-Release 200 '[1]'
    Check-Failed 'an answer that is not an object fails' (Run-Fetch) @("the latest release's tag '' is not a date")
    Reset-Case; Set-Release 200 '{"tag_name": 20261220, "assets": []}'
    Check-Failed 'a tag that is not a string fails' (Run-Fetch) @("the latest release's tag '20261220' is not a date")
    Reset-Case; Set-Release 200 '{"tag_name": "2026-12-20"}'
    Check-Failed 'a release without assets fails' (Run-Fetch) @("release 2026-12-20 has no $Top.zip")
    Reset-Case; Set-Release 200 '{"tag_name": "2026-12-20", "assets": null}'
    Check-Failed 'a release whose assets are null fails' (Run-Fetch) @("release 2026-12-20 has no $Top.zip")
    Reset-Case; Set-Release 200 '<html>'
    Check-Failed 'an answer that is not JSON fails' (Run-Fetch) @('is not JSON')
    Reset-Case
    Check-Failed 'an unreachable GitHub fails' (Run-Fetch 'http://127.0.0.1:9/release') @('could not reach')
    Reset-Case; Publish -Data ([Text.Encoding]::ASCII.GetBytes('not a zip'))
    Check-Failed 'a download that is not a zip fails' (Run-Fetch) @('does not unzip')
    Reset-Case; Publish -Data (New-Zip 'b-new' 'something-else')
    Check-Failed 'a zip without the bundle folder fails' (Run-Fetch) @("the zip holds no $Top folder")
    Reset-Case; Publish -Data (New-Zip -Stamp 'not json')
    Check-Failed 'a build record that is not JSON fails' (Run-Fetch) @('is not a build record')
    Reset-Case; Publish -Data (New-Zip -Stamp '{"id": 7}')
    Check-Failed 'a build record without an id fails' (Run-Fetch) @('names no build id')

    Reset-Case; Set-Record $null '{"id": "b-old"}'; Publish
    $r = Run-Fetch
    Check-Failed 'no installed CHANGELOG fails' $r @('.claude\statusline\CHANGELOG.md', 'was not installed here by its installer')
    Check 'no installed CHANGELOG downloads nothing' ((Downloads) -eq 0)
    Reset-Case; [IO.File]::WriteAllText((Join-Path $script:userHome '.claude\statusline\CHANGELOG.md'), "# Changes`n")
    Check-Failed 'a CHANGELOG without a date fails' (Run-Fetch) @('names no bundle date')
    Reset-Case; Set-Record '2026-12-11' $null; Publish
    $r = Run-Fetch
    Check-Failed 'no build record fails' $r @('.claude\statusline\build.json', 'repository checkout')
    Check 'no build record downloads nothing' ((Downloads) -eq 0)
    Reset-Case; Set-Record '2026-12-11' '{'
    Check-Failed 'an installed build record that is not JSON fails' (Run-Fetch) @('is not a build record')
    Reset-Case; Set-Record '2026-12-11' '[1]'
    Check-Failed 'an installed build record that is not an object fails' (Run-Fetch) @('is not a build record')
    Reset-Case; Set-Record '2026-12-11' '{"id": 7}'
    Check-Failed 'an installed build record without an id fails' (Run-Fetch) @('names no build id')
} finally {
    # Stopping the listener ends the server's wait for a connection, so it can stop.
    $listener.Stop()
    $server.Stop(); $server.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
