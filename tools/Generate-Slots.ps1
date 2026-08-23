<#
.SYNOPSIS
    Regenerates DECboid's sound slots: the silent placeholder WAVs and the
    script that registers them with the engine.

.DESCRIPTION
    The mod needs every utterance slot to exist as a real, content-registered
    sound before the game starts -- PZ's content loader populates GameSound
    objects once at load time and exposes no setters, so nothing can be
    created at runtime (see README). The bridge then overwrites these files
    in place as it synthesizes speech.

    That means the WAVs are build output, not source: they're gitignored, and
    a fresh clone has to run this script once before the mod will load.

    Pool size and the voice list come from
    42/media/lua/shared/DECboid_Config.lua, which the mod itself reads at
    runtime -- so there is one number to change, not three.

    Writes 0.3 s of silence in DECtalk's own output format (11025 Hz, mono,
    16-bit PCM), which is what an untouched slot contained before this script
    existed -- byte-for-byte identical.

.PARAMETER PoolSize
    Overrides the pool size for this run AND writes the new value back to
    DECboid_Config.lua, so the mod and the files on disk stay in agreement.
    Omit it to use whatever the config already says.

.PARAMETER Force
    Overwrite slots that already exist. Without this, existing files are left
    alone, so re-running never destroys audio the bridge just synthesized.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\Generate-Slots.ps1
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 10000)]
    [int]$PoolSize,
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$ModRoot    = Split-Path $PSScriptRoot -Parent
$SoundDir   = Join-Path $ModRoot "42\media\sound\DECboid"
$ScriptOut  = Join-Path $ModRoot "42\media\scripts\DECboid_sounds.txt"
$ConfigPath = Join-Path $ModRoot "42\media\lua\shared\DECboid_Config.lua"

# DECboid_Config.lua is the single source of truth -- the mod reads those same
# values at runtime, so parsing them here is what stops the sound files on disk
# from drifting away from what the mod expects to find.
if (-not (Test-Path $ConfigPath)) { throw "Config not found: $ConfigPath" }
$config = Get-Content -Raw -Path $ConfigPath

$poolMatch = [regex]::Match($config, '(?m)^\s*DECboid\.POOL_SIZE\s*=\s*(\d+)')
if (-not $poolMatch.Success) { throw "Could not find DECboid.POOL_SIZE in $ConfigPath" }

$voiceMatch = [regex]::Match($config, '(?m)^\s*DECboid\.VOICES\s*=\s*\{([^}]*)\}')
if (-not $voiceMatch.Success) { throw "Could not find DECboid.VOICES in $ConfigPath" }
$Voices = [regex]::Matches($voiceMatch.Groups[1].Value, '"([^"]+)"') |
          ForEach-Object { $_.Groups[1].Value }
if ($Voices.Count -eq 0) { throw "DECboid.VOICES in $ConfigPath is empty" }

if ($PSBoundParameters.ContainsKey('PoolSize')) {
    # Write the override back before generating, so the config never describes
    # a pool different from the one that just got written to disk.
    $configPoolSize = [int]$poolMatch.Groups[1].Value
    if ($PoolSize -ne $configPoolSize) {
        $updated = $config.Remove($poolMatch.Groups[1].Index, $poolMatch.Groups[1].Length).`
                           Insert($poolMatch.Groups[1].Index, [string]$PoolSize)
        [System.IO.File]::WriteAllText($ConfigPath, $updated.Replace("`r`n", "`n"))
        Write-Host "Updated DECboid.POOL_SIZE: $configPoolSize -> $PoolSize ($ConfigPath)"
    }
} else {
    $PoolSize = [int]$poolMatch.Groups[1].Value
}

Write-Host "Pool size $PoolSize, voices: $($Voices -join ', ')"

# DECtalk's output format. Keeping placeholders identical to real synthesis
# output means FMOD never sees a format change mid-session.
$SampleRate    = 11025
$Channels      = 1
$BitsPerSample = 16
$SampleCount   = 3307          # ~0.3 s

function New-SilentWav {
    <#  Returns a complete PCM WAV file as a byte array: 44-byte canonical
        header followed by zeroed sample data. #>
    param([int]$SampleRate, [int]$Channels, [int]$BitsPerSample, [int]$SampleCount)

    $blockAlign = $Channels * ($BitsPerSample / 8)
    $dataBytes  = $SampleCount * $blockAlign
    $byteRate   = $SampleRate * $blockAlign

    $stream = New-Object System.IO.MemoryStream
    $w      = New-Object System.IO.BinaryWriter($stream)
    try {
        $w.Write([char[]]"RIFF")
        $w.Write([uint32](36 + $dataBytes))   # size of everything after this field
        $w.Write([char[]]"WAVE")

        $w.Write([char[]]"fmt ")
        $w.Write([uint32]16)                  # PCM fmt chunk size
        $w.Write([uint16]1)                   # format tag: PCM
        $w.Write([uint16]$Channels)
        $w.Write([uint32]$SampleRate)
        $w.Write([uint32]$byteRate)
        $w.Write([uint16]$blockAlign)
        $w.Write([uint16]$BitsPerSample)

        $w.Write([char[]]"data")
        $w.Write([uint32]$dataBytes)
        $w.Write((New-Object byte[] $dataBytes))

        $w.Flush()
        return $stream.ToArray()
    }
    finally {
        $w.Dispose()
        $stream.Dispose()
    }
}

if (-not (Test-Path $SoundDir)) {
    New-Item -ItemType Directory -Path $SoundDir -Force | Out-Null
}

$silence = New-SilentWav -SampleRate $SampleRate -Channels $Channels `
                         -BitsPerSample $BitsPerSample -SampleCount $SampleCount

$written = 0
$skipped = 0

function Write-Slot {
    param([string]$Path)
    if ((Test-Path $Path) -and (-not $Force)) {
        $script:skipped++
        return
    }
    [System.IO.File]::WriteAllBytes($Path, $silence)
    $script:written++
}

foreach ($i in 0..($PoolSize - 1)) {
    Write-Slot (Join-Path $SoundDir ("utt_{0:d3}.wav" -f $i))
}
foreach ($voice in $Voices) {
    Write-Slot (Join-Path $SoundDir "slot_$voice.wav")
}

Write-Host "Slots: $written written, $skipped left alone ($SoundDir)"
if ($skipped -gt 0 -and -not $Force) {
    Write-Host "  (re-run with -Force to reset existing slots to silence)"
}

# The sound script has to declare exactly the slots that exist on disk, so it
# is generated from the same PoolSize rather than maintained by hand.
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("/* GENERATED by tools/Generate-Slots.ps1 -- do not edit by hand. */")
[void]$sb.AppendLine("/* Rotating pool of utterance slots; see README for why they rotate. */")
[void]$sb.AppendLine("module Base")
[void]$sb.AppendLine("{")
foreach ($i in 0..($PoolSize - 1)) {
    $name = "DECboid_Utt_{0:d3}" -f $i
    $file = "media/sound/DECboid/utt_{0:d3}.wav" -f $i
    [void]$sb.AppendLine("    sound $name")
    [void]$sb.AppendLine("    {")
    [void]$sb.AppendLine("        category = Player,")
    [void]$sb.AppendLine("        clip")
    [void]$sb.AppendLine("        {")
    [void]$sb.AppendLine("            file = $file,")
    [void]$sb.AppendLine("            distanceMax = 25,")
    [void]$sb.AppendLine("        }")
    [void]$sb.AppendLine("    }")
    if ($i -lt $PoolSize - 1) { [void]$sb.AppendLine() }
}
[void]$sb.AppendLine("}")

# LF endings, matching the rest of the tree.
[System.IO.File]::WriteAllText($ScriptOut, $sb.ToString().Replace("`r`n", "`n"))
Write-Host "Wrote $PoolSize sound definitions to $ScriptOut"
