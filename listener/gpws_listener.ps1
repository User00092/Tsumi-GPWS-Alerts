<#
  GPWS sound listener for the Tsumi GPWS script.

  Tsumi Lua scripts can't play audio files and can only read and write .json files in
  their own folder, so the script and this listener talk through JSON files here:

    queue.json      written by the script: { "session": n, "items": [ { "id": n, "sound": "pull_up" }, ... ] }
                    The listener plays ..\sounds\<sound>.mp3 for every item whose id is
                    newer than the last one it played (through WinMM mciSendString, the
                    API the original GPWSAlerts.asi uses).
    heartbeat.json  written by the listener every 500 ms: { "beat": n }. It is written to
                    a temp file and swapped in, so the script never reads half a file.
    quit.json       written by the script's "Stop Sound Listener" button.

  Start it with "Start GPWS Sound Listener.bat". It exits on its own once GTA has run
  and then closed.
#>
param(
    [int]$Volume = 1000,     # 0..1000
    [int]$PollMs = 15
)

$ErrorActionPreference = 'Continue'
$here      = Split-Path -Parent $MyInvocation.MyCommand.Path
$soundDir  = Join-Path (Split-Path -Parent $here) 'sounds'
$queuePath = Join-Path $here 'queue.json'
$hbPath    = Join-Path $here 'heartbeat.json'
$hbTemp    = Join-Path $here 'heartbeat.tmp'
$quitPath  = Join-Path $here 'quit.json'

# Only one listener at a time.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\GPWSTsumiSoundListener', [ref]$created)
if (-not $created) { exit 0 }

Add-Type -Namespace GPWS -Name Native -MemberDefinition @'
[DllImport("winmm.dll", CharSet = CharSet.Unicode)]
public static extern int mciSendString(string command, System.Text.StringBuilder ret, int retLen, System.IntPtr hwnd);
[DllImport("kernel32.dll")]
public static extern uint GetTickCount();
'@

function Now { return [long][GPWS.Native]::GetTickCount() }

# Milliseconds since $from on the 32-bit GetTickCount clock (handles wraparound).
function Elapsed([long]$from) { return ((Now) - $from + 4294967296L) % 4294967296L }

function Mci([string]$cmd) {
    $sb = New-Object System.Text.StringBuilder 128
    [void][GPWS.Native]::mciSendString($cmd, $sb, $sb.Capacity, [IntPtr]::Zero)
    return $sb.ToString()
}

$aliases = New-Object System.Collections.ArrayList   # open MCI aliases: @{ Name; Opened }
$counter = 0

function Play-Sound([string]$name) {
    if ($name -notmatch '^\w+$') { return }
    $file = Join-Path $soundDir ($name + '.mp3')
    if (-not (Test-Path -LiteralPath $file)) { return }
    $script:counter++
    $alias = 'gpws' + $script:counter
    Mci ('open "' + $file + '" type mpegvideo alias ' + $alias) | Out-Null
    Mci ("setaudio $alias volume to $Volume") | Out-Null
    Mci ("play $alias") | Out-Null
    [void]$aliases.Add(@{ Name = $alias; Opened = (Now) })
}

function Close-Finished {
    for ($i = $aliases.Count - 1; $i -ge 0; $i--) {
        $a = $aliases[$i]
        $age = Elapsed $a.Opened
        if ($age -gt 1000 -and ((Mci ("status " + $a.Name + " mode")) -ne 'playing' -or $age -gt 20000)) {
            Mci ("close " + $a.Name) | Out-Null
            $aliases.RemoveAt($i)
        }
    }
}

# Read queue.json without locking it. Returns $null if missing or half-written.
function Read-Queue {
    try {
        $fs = New-Object System.IO.FileStream($queuePath, [IO.FileMode]::Open, [IO.FileAccess]::Read,
            ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $sr = New-Object System.IO.StreamReader($fs)
            $text = $sr.ReadToEnd()
        } finally { $fs.Dispose() }
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        return ($text | ConvertFrom-Json)
    } catch { return $null }
}

$beat = 0L
function Write-Heartbeat {
    $script:beat++
    try {
        [IO.File]::WriteAllText($hbTemp, ('{ "beat": ' + $script:beat + ' }'))
        if (Test-Path -LiteralPath $hbPath) {
            [IO.File]::Replace($hbTemp, $hbPath, $null)
        } else {
            [IO.File]::Move($hbTemp, $hbPath)
        }
    } catch { }
}

function Remove-Heartbeat {
    foreach ($p in @($hbPath, $hbTemp)) { try { if (Test-Path -LiteralPath $p) { [IO.File]::Delete($p) } } catch { } }
}

# Start clean: drop a stale quit request, and don't replay what's already queued.
try { if (Test-Path -LiteralPath $quitPath) { [IO.File]::Delete($quitPath) } } catch { }

$session = $null
$lastId = 0L
$q = Read-Queue
if ($q) {
    $session = $q.session
    foreach ($it in @($q.items)) { if ([long]$it.id -gt $lastId) { $lastId = [long]$it.id } }
}

$lastWrite = [DateTime]::MinValue
try { if (Test-Path -LiteralPath $queuePath) { $lastWrite = [IO.File]::GetLastWriteTimeUtc($queuePath) } } catch { }

$lastHeartbeat = -100000L
$lastGtaCheck = -100000L
$gtaSeen = $false
$gtaGoneSince = 0L

try {
    while ($true) {
        if ((Elapsed $lastHeartbeat) -ge 500) {
            Write-Heartbeat
            Close-Finished
            $lastHeartbeat = Now
        }

        # Exit once GTA has been running and then closes.
        if ((Elapsed $lastGtaCheck) -ge 5000) {
            $lastGtaCheck = Now
            if (Get-Process -Name 'GTA5', 'GTA5_Enhanced' -ErrorAction SilentlyContinue) {
                $gtaSeen = $true; $gtaGoneSince = 0L
            } elseif ($gtaSeen) {
                if ($gtaGoneSince -eq 0) { $gtaGoneSince = Now }
                elseif ((Elapsed $gtaGoneSince) -gt 10000) { break }
            }
        }

        if (Test-Path -LiteralPath $quitPath) {
            try { [IO.File]::Delete($quitPath) } catch { }
            break
        }

        # Only re-read the queue when the file changed.
        $wt = [DateTime]::MinValue
        try { if (Test-Path -LiteralPath $queuePath) { $wt = [IO.File]::GetLastWriteTimeUtc($queuePath) } } catch { }
        if ($wt -ne $lastWrite) {
            $q = Read-Queue
            if ($q) {
                $lastWrite = $wt
                if ($q.session -ne $session) {
                    # The script restarted: its ids start again from 1.
                    $session = $q.session
                    $lastId = 0L
                }
                foreach ($it in (@($q.items) | Sort-Object { [long]$_.id })) {
                    $id = [long]$it.id
                    if ($id -gt $lastId) {
                        Play-Sound ([string]$it.sound)
                        $lastId = $id
                    }
                }
            }
            # If it couldn't be parsed (half-written), $lastWrite is unchanged: retry next poll.
        }

        Start-Sleep -Milliseconds $PollMs
    }
} finally {
    foreach ($a in $aliases) { Mci ("close " + $a.Name) | Out-Null }
    Remove-Heartbeat
    $mutex.ReleaseMutex()
}
