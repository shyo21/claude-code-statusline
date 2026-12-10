# Installs this folder's status line on this Windows machine, or updates an earlier install.
# HANDOFF.md says when to run it and what to do when it stops:
#   powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 [-Theme yes|no] [-Yes key,key]
# Exit codes: 0 done (DONE); 2 stopped for the person (STOP and NEXT say what to ask and how to run
# again); 1 a step failed (FAILED says which and why). It runs on the Windows PowerShell 5.1 every
# Windows has, so it uses nothing newer. Keep it ASCII: 5.1 reads a script without a byte order mark
# in the system code page.
param(
    [string]$Theme,
    [string[]]$Yes = @()
)
$ErrorActionPreference = 'Stop'
$Keys = @{
    'usage'      = "the usage part may read Claude Code's login token and call the usage endpoint"
    'statusline' = 'replace the statusLine already in settings.json'
    'theme-file' = "replace a themes\dark-ansi-gray.json that differs from this bundle's"
    'skill'        = 'replace an edited file of the claude-code-statusline-update skill'
    'skill-folder' = 'remove files this bundle never shipped from the claude-code-statusline-update skill folder'
}
$YesKeys = @($Yes | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$unknown = @($YesKeys | Where-Object { -not $Keys.ContainsKey($_) })
if ($unknown.Count) { [Console]::Out.WriteLine("FAILED: unknown -Yes key: $($unknown -join ', ') (known: $($Keys.Keys -join ', '))"); exit 1 }
if ($Theme -and @('yes', 'no') -notcontains $Theme) { [Console]::Out.WriteLine("FAILED: -Theme takes yes or no, not $Theme"); exit 1 }

$Here = $PSScriptRoot
$Home_ = $env:USERPROFILE
$Claude = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $Home_ '.claude' }
$Settings = Join-Path $Claude 'settings.json'
$Themes = Join-Path $Claude 'themes'
$ProgDir = Join-Path $Home_ '.claude\statusline'
$Prog = Join-Path $ProgDir 'claude-statusline.exe'
$Stamp = Join-Path $ProgDir 'source.sha256'
$Csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$ThemeName = 'custom:dark-ansi-gray'
$ThemeFile = 'dark-ansi-gray.json'
$SkillDir = Join-Path $Claude 'skills\claude-code-statusline-update'
$SkillFiles = @('SKILL.md', 'fetch.ps1')
# The hashes of the skill files this installer last wrote: a copy that matches neither them nor the
# bundle's was edited by someone.
$SkillStamp = Join-Path $ProgDir 'skill.json'
# The bundle's build id, which the update skill compares with a release's.
$BuildRecord = Join-Path $ProgDir 'build.json'
# An install without an installed CHANGELOG.md came from the first bundle, which did not copy it.
$FirstBundle = '2026-12-06'
$Utf8 = New-Object Text.UTF8Encoding $false
# PowerShell names are case-blind and its scopes dynamic: a function's local $theme would hide the
# -Theme parameter from everything it calls, so no local reuses a script-level name.
$BackupDir = Join-Path $Home_ ("claude-statusline-backup-" + (Get-Date -Format 'yyyy-MM-dd'))
$script:BackupUsed = $false

function Say([string]$Line) { [Console]::Out.WriteLine($Line) }
function Ok([string]$What) { Say "ok: $What" }
function Changed([string]$What) { Say "changed: $What" }
function Stop-Install([string]$Reason, [string]$Needs) { throw (New-Object Management.Automation.RuntimeException "STOP`n$Reason`n$Needs") }
function Stop-ForConsent([string]$Key, [string]$Reason) {
    if ($YesKeys -notcontains $Key) { Stop-Install $Reason "ask the person; if they agree, run again with -Yes $Key" }
}
function Fail([string]$Why) { throw (New-Object Management.Automation.RuntimeException "FAILED`n$Why") }

function Read-Text([string]$Path) { return [IO.File]::ReadAllText($Path, $Utf8) }
function Write-Text([string]$Path, [string]$Text) {
    # A new file moved into place: a link there is replaced, not written through.
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $tmp = Join-Path (Split-Path $Path) ('.' + (Split-Path $Path -Leaf) + '.new')
    [IO.File]::WriteAllText($tmp, $Text, $Utf8)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    Move-Item -LiteralPath $tmp -Destination $Path
}
function Is-Link([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    return [bool]((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)
}
# Windows PowerShell turns a native program's stderr line into a terminating error under 'Stop'.
function Run-Native([string]$Exe, [string[]]$ArgList) {
    $ErrorActionPreference = 'Continue'
    $lines = @(& $Exe @ArgList 2>&1 | ForEach-Object { "$_" })
    $script:NativeCode = $LASTEXITCODE
    return $lines
}
function Get-Sha256([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() }
function Changelog-Dates([string]$Path) {
    return @([regex]::Matches((Read-Text $Path), '(?m)^## (\d{4}-\d{2}-\d{2})\r?$') | ForEach-Object { $_.Groups[1].Value })
}

# Copies a file into the dated backup folder, keeping its place under the profile. The first copy of
# the day stays: a later run must not replace the state before the first change.
function Save-Backup([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $full = [IO.Path]::GetFullPath($Path)
    $rel = if ($full.StartsWith($Home_, [StringComparison]::OrdinalIgnoreCase)) { $full.Substring($Home_.Length).TrimStart('\') } else { $full.Replace(':', '') }
    $dest = Join-Path $BackupDir $rel
    $script:BackupUsed = $true
    if (Test-Path -LiteralPath $dest) { return }
    New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
    if (Test-Path -LiteralPath $full -PathType Container) { Copy-Item -LiteralPath $full -Destination $dest -Recurse; return }
    [IO.File]::WriteAllBytes($dest, [IO.File]::ReadAllBytes($full))
}

function Read-Settings {
    if (-not (Test-Path -LiteralPath $Settings)) { return New-Object PSObject }
    try { $data = (Read-Text $Settings) | ConvertFrom-Json } catch { $data = $null }
    if ($data -isnot [Management.Automation.PSCustomObject]) {
        Stop-Install "$Settings is not a plain JSON object" 'fix the file by hand (comments and trailing commas are not read), then run again'
    }
    return $data
}
# JSON with two-space indents, the way Claude Code writes settings.json. Windows PowerShell's own
# ConvertTo-Json pads with ragged spaces and writes <, >, & and ' as \u escapes.
function Format-JsonString([string]$Text) {
    $sb = New-Object Text.StringBuilder '"'
    foreach ($c in $Text.ToCharArray()) {
        switch ($c) {
            '"' { [void]$sb.Append('\"') }
            '\' { [void]$sb.Append('\\') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default { if ([int]$c -lt 0x20) { [void]$sb.Append(('\u{0:x4}' -f [int]$c)) } else { [void]$sb.Append($c) } }
        }
    }
    return $sb.Append('"').ToString()
}
function Format-Json($Value, [int]$Depth) {
    $pad = '  ' * ($Depth + 1)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [Management.Automation.PSCustomObject]) {
        $props = @($Value.PSObject.Properties)
        if (-not $props.Count) { return '{}' }
        $items = @($props | ForEach-Object { $pad + (Format-JsonString $_.Name) + ': ' + (Format-Json $_.Value ($Depth + 1)) })
        return "{`n" + ($items -join ",`n") + "`n" + ('  ' * $Depth) + '}'
    }
    if ($Value -is [Array]) {
        if (-not $Value.Count) { return '[]' }
        $items = @($Value | ForEach-Object { $pad + (Format-Json $_ ($Depth + 1)) })
        return "[`n" + ($items -join ",`n") + "`n" + ('  ' * $Depth) + ']'
    }
    if ($Value -is [string]) { return Format-JsonString $Value }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [ValueType]) { return [Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture) }
    Fail "settings.json holds a value this installer cannot write back: $($Value.GetType().FullName)"
}

function Get-Prop($Obj, [string]$Name) {
    $p = $Obj.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# The command Claude Code runs through Git Bash, which drops backslashes and cuts at a space.
function Get-Command-Path {
    $path = $Prog -replace '\\', '/'
    if ($path -notmatch ' ') { return $path }
    if (-not (Test-Path -LiteralPath $Prog)) { return $null }
    $short = (New-Object -ComObject Scripting.FileSystemObject).GetFile($Prog).ShortPath -replace '\\', '/'
    if ($short -match ' ') { Stop-Install "$Prog has a space and its drive keeps no short (8.3) names, so Git Bash cannot run it" 'tell the person; the status line cannot be installed under this profile folder as it is' }
    return $short
}
function Is-Ours($StatusLine) {
    if ($null -eq $StatusLine -or $StatusLine -isnot [Management.Automation.PSCustomObject]) { return $false }
    $cmd = [string](Get-Prop $StatusLine 'command')
    $long = $Prog -replace '\\', '/'
    if ($cmd -eq $long) { return $true }
    if ((Test-Path -LiteralPath $Prog) -and $long -match ' ') {
        return $cmd -eq ((New-Object -ComObject Scripting.FileSystemObject).GetFile($Prog).ShortPath -replace '\\', '/')
    }
    return $false
}

function Test-Requirements {
    if (-not (Test-Path -LiteralPath $Csc)) { Stop-Install "$Csc is missing (.NET Framework 4.x, part of Windows 10 and 11)" 'tell the person; turn on .NET Framework 4.8 in Windows Features, then run again' }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Stop-Install 'git is missing (the tests and the status line call it; Claude Code on Windows needs Git for Windows anyway)' 'ask the person to install Git for Windows, then run again' }
}

# Every question, before anything changes.
function Get-Plan($Data) {
    $first = -not (Test-Path -LiteralPath $Prog)
    if ($first -and $YesKeys -notcontains 'usage') {
        Stop-Install ("the usage part reads Claude Code's login token from $Claude\.credentials.json and calls " +
            'GET https://api.anthropic.com/api/oauth/usage, the undocumented endpoint Claude Code''s /usage screen uses, ' +
            'through curl.exe at most once every five minutes across all sessions; there is no switch to turn it off ' +
            '(HANDOFF.md, "Tell the person before installing")') 'ask the person whether to go on; if they agree, run again with -Yes usage, and if not, install nothing'
    }
    $current = Get-Prop $Data 'statusLine'
    if ($null -ne $current -and -not (Is-Ours $current)) {
        Stop-ForConsent 'statusline' "$Settings already has a statusLine: $($current | ConvertTo-Json -Compress -Depth 20). Show it to the person; it stays in the backup if replaced"
    }
    $inUse = [string](Get-Prop $Data 'theme')
    if (-not $Theme) {
        $want = $inUse -eq $ThemeName
        if ($first -and -not $want) {
            $other = if ($inUse) { " They use the theme '$inUse', which it would replace." } else { '' }
            Stop-Install ("the theme dark-ansi-gray is Claude Code's dark-ansi with the dim text brightened, so the status line's " +
                'connecting words show white; on any theme other than dark-ansi it also switches the whole interface to the ' +
                "terminal's ANSI palette.$other") 'ask the person whether they want it; run again with -Theme yes, or with -Theme no'
        }
    } else {
        $want = $Theme -eq 'yes'
    }
    if ($want) {
        $dest = Join-Path $Themes $ThemeFile
        $src = Join-Path $Here "theme\$ThemeFile"
        if (Is-Link $dest) {
            Stop-ForConsent 'theme-file' "$dest is a link: someone made it. Compare it with $src"
        } elseif ((Test-Path -LiteralPath $dest) -and (Get-Sha256 $dest) -ne (Get-Sha256 $src)) {
            Stop-ForConsent 'theme-file' "$dest differs from this bundle's: someone made or edited it. Compare it with $src"
        }
    }
    Test-SkillPlan
    return @{ First = $first; Theme = $want }
}

function Get-SkillStamp {
    if (-not (Test-Path -LiteralPath $SkillStamp)) { return $null }
    try { $data = (Read-Text $SkillStamp) | ConvertFrom-Json } catch {
        # The parser's message can span lines, and a line break would split the STOP line from NEXT.
        Stop-Install "$SkillStamp is not JSON ($(($_.Exception.Message -replace '\s+', ' ').Trim()))" 'show it to the person; this installer wrote it, and it can be deleted'
    }
    if ($data -isnot [Management.Automation.PSCustomObject]) {
        Stop-Install "$SkillStamp is not an object" 'show it to the person; this installer wrote it, and it can be deleted'
    }
    return $data
}

function Test-SkillPlan {
    if (Is-Link $SkillDir) { Stop-Install "$SkillDir is a link, not a folder this installer made" 'show it to the person; remove the link if they agree, then run again' }
    $extra = if (Test-Path -LiteralPath $SkillDir) { @(Get-ChildItem -LiteralPath $SkillDir -Force | Where-Object { $SkillFiles -notcontains $_.Name }) } else { @() }
    if ($extra.Count) {
        Stop-ForConsent 'skill-folder' "$SkillDir holds files this bundle never shipped: $(@($extra | ForEach-Object { $_.Name }) -join ', '); they would be removed (with a backup)"
    }
    $stamp = Get-SkillStamp
    foreach ($name in $SkillFiles) {
        $dest = Join-Path $SkillDir $name
        $src = Join-Path $Here "skill\claude-code-statusline-update\$name"
        if (-not (Test-Path -LiteralPath $dest)) { continue }
        $link = Is-Link $dest
        if (-not $link -and (Get-Sha256 $dest) -eq (Get-Sha256 $src)) { continue }
        $known = if ($null -ne $stamp) { [string](Get-Prop $stamp $name) } else { '' }
        if ($link -or (Get-Sha256 $dest) -ne $known) {
            $where = if ($link) { 'a link' } else { 'a file this installer did not write' }
            Stop-ForConsent 'skill' "$dest is ${where}: someone edited it. Compare it with $src and carry the edit over if it is still wanted"
        }
    }
}

function Invoke-Tests {
    Say 'running the tests (statusline.test.ps1)'
    $out = @(Run-Native 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Here 'statusline.test.ps1')))
    $code = $script:NativeCode
    $last = if ($out.Count) { $out[-1].Trim() } else { '' }
    if ($code -ne 0 -or $last -notmatch '^\d+ passed, 0 failed$') {
        Fail ("the tests failed on this machine (exit $code):`n" + (($out | Select-Object -Last 20) -join "`n"))
    }
    Ok "tests: $last"
}

function Install-Program {
    $digest = Get-Sha256 (Join-Path $Here 'statusline.cs')
    if ((Test-Path -LiteralPath $Prog) -and (Test-Path -LiteralPath $Stamp) -and (Read-Text $Stamp).Trim() -eq $digest) {
        Ok "$Prog is current"
        return
    }
    New-Item -ItemType Directory -Force -Path $ProgDir | Out-Null
    $new = Join-Path $ProgDir 'claude-statusline.new.exe'
    $out = @(Run-Native $Csc @('/nologo', '/optimize', "/out:$new", (Join-Path $Here 'statusline.cs')))
    if ($script:NativeCode -ne 0) { Fail ("csc failed:`n" + ($out -join "`n")) }
    if (Test-Path -LiteralPath $Prog) {
        # A session drawing with the program keeps it open, which blocks overwriting or deleting it
        # but not renaming it: move it aside, and clear what earlier runs moved aside.
        Move-Item -LiteralPath $Prog -Destination (Join-Path $ProgDir ("claude-statusline.old-" + [DateTime]::Now.Ticks + '.exe'))
    }
    Move-Item -LiteralPath $new -Destination $Prog
    Get-ChildItem -LiteralPath $ProgDir -Filter 'claude-statusline.old-*.exe' | ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Force } catch { Say "note: $($_.Exception.Message); $($_.TargetObject) goes at the next run" }
    }
    [IO.File]::WriteAllText($Stamp, "$digest`n", $Utf8)
    Changed "compiled $Prog"
}

function Show-News {
    $installed = Join-Path $ProgDir 'CHANGELOG.md'
    $have = $FirstBundle
    if (Test-Path -LiteralPath $installed) { $d = @(Changelog-Dates $installed); if ($d.Count) { $have = $d[0] } }
    $newer = @(Changelog-Dates (Join-Path $Here 'CHANGELOG.md') | Where-Object { $_ -gt $have })
    if ($newer.Count) { Say "CHANGES: CHANGELOG.md has entries newer than the installed copy ($have): $($newer -join ', ')" }
}

function Install-Copy([string]$Src, [string]$Dest, [bool]$Keep) {
    if ((Test-Path -LiteralPath $Dest) -and -not (Is-Link $Dest) -and (Get-Sha256 $Dest) -eq (Get-Sha256 $Src)) { Ok "$Dest is current"; return }
    if ($Keep) { Save-Backup $Dest }
    New-Item -ItemType Directory -Force -Path (Split-Path $Dest) | Out-Null
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Force }
    [IO.File]::WriteAllBytes($Dest, [IO.File]::ReadAllBytes($Src))
    Changed "installed $Dest"
}

function Install-Skill {
    if (Test-Path -LiteralPath $SkillDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $SkillDir -Force | Where-Object { $SkillFiles -notcontains $_.Name })) {
            Save-Backup $f.FullName
            Remove-Item -LiteralPath $f.FullName -Recurse -Force
            Changed "removed $($f.FullName) (backup in $BackupDir)"
        }
    }
    $stamp = [ordered]@{}
    foreach ($name in $SkillFiles) {
        $src = Join-Path $Here "skill\claude-code-statusline-update\$name"
        $stamp[$name] = Get-Sha256 $src
        Install-Copy $src (Join-Path $SkillDir $name) $true
    }
    $text = '{' + (@($stamp.Keys | ForEach-Object { '"' + $_ + '": "' + $stamp[$_] + '"' }) -join ', ') + "}`n"
    if (-not (Test-Path -LiteralPath $SkillStamp) -or (Read-Text $SkillStamp) -ne $text) { Write-Text $SkillStamp $text }
}

# Keeps the bundle's build id beside the program. A folder without one (a repository checkout) leaves
# none rather than an earlier bundle's: the update skill then says it cannot compare.
function Save-Build {
    $src = Join-Path $Here 'build.json'
    if (Test-Path -LiteralPath $src) {
        if (-not (Test-Path -LiteralPath $BuildRecord) -or (Get-Sha256 $BuildRecord) -ne (Get-Sha256 $src)) { Write-Text $BuildRecord (Read-Text $src) }
    } elseif (Test-Path -LiteralPath $BuildRecord) {
        Remove-Item -LiteralPath $BuildRecord -Force
    }
}

function Write-Settings($Data, [bool]$WantTheme) {
    $changed = @()
    if (-not (Is-Ours (Get-Prop $Data 'statusLine'))) {
        $cmd = Get-Command-Path
        $line = New-Object PSObject
        $line | Add-Member NoteProperty type 'command'
        $line | Add-Member NoteProperty command $cmd
        $line | Add-Member NoteProperty padding 0
        $line | Add-Member NoteProperty refreshInterval 5
        $Data | Add-Member NoteProperty statusLine $line -Force
        $changed += 'statusLine'
    }
    if ($WantTheme -and [string](Get-Prop $Data 'theme') -ne $ThemeName) {
        $Data | Add-Member NoteProperty theme $ThemeName -Force
        $changed += 'theme'
    }
    if (-not $changed.Count) { Ok ("$Settings has the statusLine" + $(if ($WantTheme) { ' and the theme' } else { '' })); return }
    Save-Backup $Settings
    Write-Text $Settings ((Format-Json $Data 0) + "`n")
    Changed "set $($changed -join ' and ') in $Settings"
}

# One live render in a throwaway repository: two lines, the first naming it and its branch.
function Test-Render {
    $repo = Join-Path ([IO.Path]::GetTempPath()) ("statusline-check-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $repo | Out-Null
    try {
        $out = @(Run-Native 'git' @('init', '-q', '-b', 'main', $repo))
        if ($script:NativeCode -ne 0) { Fail ("git init failed in ${repo}:`n" + ($out -join "`n")) }
        $payload = '{"cwd":"' + ($repo -replace '\\', '\\') + '","model":{"display_name":"Test"}}'
        $psi = New-Object Diagnostics.ProcessStartInfo $Prog
        $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $Utf8; $psi.WorkingDirectory = $repo
        $p = [Diagnostics.Process]::Start($psi)
        $stdin = New-Object IO.StreamWriter($p.StandardInput.BaseStream, $Utf8)
        $stdin.Write($payload); $stdin.Close()
        $out = $p.StandardOutput.ReadToEnd(); $err = $p.StandardError.ReadToEnd()
        if (-not $p.WaitForExit(30000)) { $p.Kill(); Fail 'the check render did not finish in 30 seconds' }
    } finally {
        Remove-Item -LiteralPath $repo -Recurse -Force
    }
    $lines = @($out -split "`r?`n" | ForEach-Object { $_ -replace "$([char]27)\[[0-9;]*m", '' } | Where-Object { $_.Trim() })
    $name = Split-Path $repo -Leaf
    if ($p.ExitCode -ne 0 -or $lines.Count -ne 2 -or $lines[0] -notmatch [regex]::Escape($name) -or $lines[0] -notmatch 'main') {
        Fail "the check render did not draw the two lines (exit $($p.ExitCode)):`n$out$err"
    }
    Ok "check render: $($lines[0].Trim())"
}

$bundle = @(Changelog-Dates (Join-Path $Here 'CHANGELOG.md'))[0]
Say ("claude-code-statusline Windows bundle ${bundle}: " + $(if (Test-Path -LiteralPath $Prog) { 'update' } else { 'install' }))
try {
    Test-Requirements
    $data = Read-Settings
    $plan = Get-Plan $data
    Invoke-Tests
    if (-not $plan.First) { Show-News }
    Install-Program
    Install-Copy (Join-Path $Here 'CHANGELOG.md') (Join-Path $ProgDir 'CHANGELOG.md') $false
    Install-Skill
    Write-Settings $data $plan.Theme
    if ($plan.Theme) { Install-Copy (Join-Path $Here "theme\$ThemeFile") (Join-Path $Themes $ThemeFile) $true }
    Test-Render
    Save-Build
} catch {
    $parts = "$($_.Exception.Message)" -split "`n", 3
    if ($parts[0] -eq 'STOP') { Say "STOP: $($parts[1])"; Say "NEXT: $($parts[2])"; exit 2 }
    if ($parts[0] -eq 'FAILED') { Say "FAILED: $($parts[1..2] -join "`n")"; exit 1 }
    Say "FAILED: $($_.Exception.Message) ($($_.InvocationInfo.PositionMessage))"
    exit 1
}
if ($script:BackupUsed) { Say "backups of everything changed: $BackupDir" }
Say 'DONE'
if ($plan.First) {
    Say 'PERSON: look at the status line in Claude Code, the branch icon included (a box means the terminal font is not a Nerd Font); running sessions pick it up by themselves, and the usage part appears after the next response'
}
exit 0
