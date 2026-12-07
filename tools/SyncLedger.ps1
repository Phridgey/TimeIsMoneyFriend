# SyncLedger: lets each account's TIMF Ledger show the other accounts too.
#
# Each WoW account keeps its own Ledger (AuxStatsDB in WTF\Account\<ACCOUNT>\SavedVariables\
# TimeIsMoneyFriend.lua). This copies every account's own lines into the other accounts'
# files (AuxStatsDB.imported[<ACCOUNT>]) and notes each file's account name (AuxStatsDB.account).
# Run it with WoW closed: the game rewrites these files when it logs out.
# Each file is backed up first as TimeIsMoneyFriend.lua.bak-sync.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($args.Count -gt 0) { $root = $args[0] }
$accountsDir = Join-Path $root 'WTF\Account'
if (-not (Test-Path $accountsDir)) { $accountsDir = Join-Path $root 'WTF/Account' }

if (Get-Process -Name 'WoW' -ErrorAction SilentlyContinue) {
    Write-Host 'WoW is running. Close every WoW window first, then run this again.'
    exit 1
}

$enc = [System.Text.Encoding]::GetEncoding(28591)   # bytes in, same bytes out

function Find-Block([string]$text) {
    # AuxStatsDB = { ... } at the start of a line, up to the closing } at the start of a line
    $m = [regex]::Match($text, '(?m)^AuxStatsDB = \{\r?\n')
    if (-not $m.Success) { return $null }
    $end = [regex]::Match($text.Substring($m.Index + $m.Length), '(?m)^\}')
    if (-not $end.Success) { return $null }
    return @{ Start = $m.Index; BodyStart = $m.Index + $m.Length; BodyEnd = $m.Index + $m.Length + $end.Index }
}

# a top-level entry of the block: from its line to the line that closes it ("\t},")
function Remove-Entry([string]$body, [string]$key) {
    $pattern = '(?ms)^\t\["' + [regex]::Escape($key) + '"\] = \{\r?\n.*?^\t\},?\r?\n'
    $body = [regex]::Replace($body, $pattern, '')
    $body = [regex]::Replace($body, '(?m)^\t\["' + [regex]::Escape($key) + '"\] = "[^"\r\n]*",?\r?\n', '')
    return $body
}

$files = @{}
foreach ($dir in Get-ChildItem -Path $accountsDir -Directory) {
    $f = Join-Path $dir.FullName 'SavedVariables\TimeIsMoneyFriend.lua'
    if (-not (Test-Path $f)) { $f = Join-Path $dir.FullName 'SavedVariables/TimeIsMoneyFriend.lua' }
    if (Test-Path $f) { $files[$dir.Name] = $f }
}
if ($files.Count -lt 2) { Write-Host 'Found fewer than two accounts with a TIMF ledger; nothing to do.'; exit 0 }

# read every account's own lines
$own = @{}
$texts = @{}
foreach ($acct in $files.Keys) {
    $text = [System.IO.File]::ReadAllText($files[$acct], $enc)
    $texts[$acct] = $text
    $b = Find-Block $text
    $lines = New-Object System.Collections.Generic.List[string]
    if ($b) {
        $body = $text.Substring($b.BodyStart, $b.BodyEnd - $b.BodyStart)
        $ev = [regex]::Match($body, '(?ms)^\t\["events"\] = \{\r?\n(.*?)^\t\}')
        if ($ev.Success) {
            foreach ($s in [regex]::Matches($ev.Groups[1].Value, '"((?:[^"\\\r\n]|\\.)*)"')) { $lines.Add($s.Groups[1].Value) }
        }
    }
    $own[$acct] = $lines
    Write-Host ("{0}: {1} lines of its own" -f $acct, $lines.Count)
}

foreach ($acct in $files.Keys) {
    $text = $texts[$acct]
    $nl = "`n"; if ($text.Contains("`r`n")) { $nl = "`r`n" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("`t[`"account`"] = `"$acct`",$nl")
    [void]$sb.Append("`t[`"imported`"] = {$nl")
    foreach ($other in ($files.Keys | Sort-Object)) {
        if ($other -eq $acct) { continue }
        [void]$sb.Append("`t`t[`"$other`"] = {$nl")
        foreach ($l in $own[$other]) { [void]$sb.Append("`t`t`t`"$l`",$nl") }
        [void]$sb.Append("`t`t},$nl")
    }
    [void]$sb.Append("`t},$nl")

    $b = Find-Block $text
    if ($b) {
        $body = $text.Substring($b.BodyStart, $b.BodyEnd - $b.BodyStart)
        $body = Remove-Entry $body 'imported'
        $body = Remove-Entry $body 'account'
        $new = $text.Substring(0, $b.BodyStart) + $sb.ToString() + $body + $text.Substring($b.BodyEnd)
    } else {
        $new = $text.TrimEnd() + $nl + 'AuxStatsDB = {' + $nl + $sb.ToString() + '}' + $nl
    }
    Copy-Item -LiteralPath $files[$acct] -Destination ($files[$acct] + '.bak-sync') -Force
    [System.IO.File]::WriteAllText($files[$acct], $new, $enc)
    Write-Host ("{0}: now also holds the other accounts' lines" -f $acct)
}
Write-Host 'Done.'
