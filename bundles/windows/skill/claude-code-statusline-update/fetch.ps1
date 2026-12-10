# Finds the latest claude-code-statusline release for Windows and tells whether it differs from the
# install. Prints INSTALLED, RELEASE and TEMP lines as it learns them, then one result line: CURRENT
# (nothing to install, the download removed), NEW <bundle folder> (exit 0), or FAILED (exit 1,
# nothing installed). SKILL.md beside this file says what to do with each. Runs on the Windows
# PowerShell 5.1 every Windows has, as install.ps1 does; keep it ASCII.
$ErrorActionPreference = 'Stop'
# GitHub refuses the TLS versions 5.1 offers by default.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
# The tests point this at a local server.
$Api = if ($env:CLAUDE_STATUSLINE_UPDATE_API) { $env:CLAUDE_STATUSLINE_UPDATE_API } else { 'https://api.github.com/repos/shyo21/claude-code-statusline/releases/latest' }
$Top = 'claude-code-statusline-windows'
# What the installer leaves beside the program: the bundle's CHANGELOG.md and build.json.
$ProgDir = Join-Path $env:USERPROFILE '.claude\statusline'
$DateRx = '^\d{4}-\d{2}-\d{2}$'
$Utf8 = New-Object Text.UTF8Encoding $false

function Fail([string]$Why) { throw (New-Object Management.Automation.RuntimeException "FAILED-REASON:$Why") }

function Get-Prop($Obj, [string]$Name) {
    if ($null -eq $Obj -or $Obj -isnot [Management.Automation.PSCustomObject]) { return $null }
    $p = $Obj.PSObject.Properties[$Name]
    if ($p) { return $p.Value } else { return $null }
}

# The message of an exception and of each exception inside it: the outer one alone often says only
# that sending the request failed.
function Get-Reason([Exception]$E) {
    $parts = @()
    for ($x = $E; $null -ne $x; $x = $x.InnerException) { if ($parts -notcontains $x.Message) { $parts += $x.Message } }
    return $parts -join ' / '
}

# Saves the answer for $Url to $OutFile, or returns it as text without one.
function Invoke-Get([string]$Url, [string]$Accept, [string]$OutFile) {
    $h = @{ Accept = $Accept; 'User-Agent' = 'claude-code-statusline-update' }
    try {
        if ($OutFile) { Invoke-WebRequest -Uri $Url -Headers $h -TimeoutSec 60 -UseBasicParsing -OutFile $OutFile | Out-Null; return }
        $r = Invoke-WebRequest -Uri $Url -Headers $h -TimeoutSec 60 -UseBasicParsing
    } catch [Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { Fail "could not reach ${Url}: $(Get-Reason $_.Exception)" }
        $body = "$($_.ErrorDetails.Message)"
        if (-not $body) { try { $body = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } catch { } }
        if ($body.Length -gt 300) { $body = $body.Substring(0, 300) }
        Fail "GitHub answered $([int]$resp.StatusCode) for ${Url}: $body"
    } catch {
        Fail "could not reach ${Url}: $(Get-Reason $_.Exception)"
    }
    if ($r.Content -is [byte[]]) { return $Utf8.GetString($r.Content) }
    return [string]$r.Content
}

function Get-Installed {
    $changelog = Join-Path $ProgDir 'CHANGELOG.md'; $record = Join-Path $ProgDir 'build.json'
    if (-not (Test-Path -LiteralPath $changelog)) {
        Fail "no ${changelog}: the status line was not installed here by its installer. Install it from the release zip by hand (its HANDOFF.md)"
    }
    $dates = @([regex]::Matches([IO.File]::ReadAllText($changelog, $Utf8), '(?m)^## (\d{4}-\d{2}-\d{2})\r?$') | ForEach-Object { $_.Groups[1].Value })
    if (-not $dates.Count) { Fail "$changelog names no bundle date; show it to the person" }
    if (-not (Test-Path -LiteralPath $record)) {
        Fail "no ${record}: the install came from a repository checkout or a bundle from before the update skill, so what is installed cannot be compared with a release. Install the latest release zip by hand (its HANDOFF.md)"
    }
    try { $rec = [IO.File]::ReadAllText($record, $Utf8) | ConvertFrom-Json } catch { Fail "$record is not a build record ($($_.Exception.Message)); show it to the person" }
    if ($rec -isnot [Management.Automation.PSCustomObject]) { Fail "$record is not a build record; show it to the person" }
    $build = Get-Prop $rec 'id'
    if ($build -isnot [string]) { Fail "$record names no build id; show it to the person" }
    return $dates[0], $build
}

function Get-Release {
    $raw = Invoke-Get $Api 'application/vnd.github+json' ''
    try { $rel = $raw | ConvertFrom-Json } catch { Fail "GitHub's answer for $Api is not JSON ($($_.Exception.Message))" }
    $tag = Get-Prop $rel 'tag_name'
    if (-not ($tag -is [string] -and $tag -match $DateRx)) { Fail "the latest release's tag '$tag' is not a date" }
    foreach ($a in @(Get-Prop $rel 'assets')) {
        if ((Get-Prop $a 'name') -eq "$Top.zip") {
            $digest = [string](Get-Prop $a 'digest')
            if (-not $digest.StartsWith('sha256:')) { Fail "GitHub gave no SHA-256 for $Top.zip of release $tag" }
            $url = Get-Prop $a 'browser_download_url'
            if ($url -isnot [string]) { Fail "GitHub gave no download address for $Top.zip of release $tag" }
            return $tag, $url, $digest.Substring(7).ToLowerInvariant()
        }
    }
    Fail "release $tag has no $Top.zip"
}

# The release's build id, or $null for a release from before build ids.
function Get-BuildId([string]$Bundle) {
    if (-not (Test-Path -LiteralPath $Bundle -PathType Container)) { Fail "the zip holds no $Top folder" }
    $stamp = Join-Path $Bundle 'build.json'
    if (-not (Test-Path -LiteralPath $stamp)) { return $null }
    try { $b = [IO.File]::ReadAllText($stamp, $Utf8) | ConvertFrom-Json } catch { Fail "$stamp is not a build record ($($_.Exception.Message))" }
    $id = Get-Prop $b 'id'
    if ($id -isnot [string]) { Fail "$stamp names no build id" }
    return $id
}

function Invoke-Fetch {
    $date, $build = Get-Installed
    Write-Output "INSTALLED: $date"
    $tag, $url, $want = Get-Release
    Write-Output "RELEASE: $tag"
    if ([string]::CompareOrdinal($date, $tag) -gt 0) {
        Write-Output "CURRENT: the installed bundle $date is newer than the latest release $tag"
        return
    }
    $temp = Join-Path ([IO.Path]::GetTempPath()) ("claude-code-statusline-update-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        $zip = Join-Path $temp "$Top.zip"
        Invoke-Get $url 'application/octet-stream' $zip
        $got = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($got -ne $want) { Fail "the downloaded $Top.zip has SHA-256 $got, GitHub published $want; nothing was unzipped" }
        try { Expand-Archive -LiteralPath $zip -DestinationPath $temp } catch { Fail "the downloaded $Top.zip does not unzip: $($_.Exception.Message)" }
        Remove-Item -LiteralPath $zip
        $bundle = Join-Path $temp $Top
        $theirs = Get-BuildId $bundle
        # A release from before build ids: only the date tells it apart.
        $newer = if ($theirs) { $theirs -ne $build } else { [string]::CompareOrdinal($tag, $date) -gt 0 }
        if (-not $newer) {
            Remove-Item -LiteralPath $temp -Recurse -Force
            Write-Output "CURRENT: release $tag is what is installed"
            return
        }
    } catch {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    Write-Output "TEMP: $temp"
    Write-Output "NEW: $bundle"
}

try {
    Invoke-Fetch
    exit 0
} catch {
    $m = $_.Exception.Message
    if ($m.StartsWith('FAILED-REASON:')) { Write-Output "FAILED: $($m.Substring(14))" } else { Write-Output "FAILED: $m" }
    exit 1
}
