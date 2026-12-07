param(
    [ValidateSet('antigravity', 'claude', 'codex', 'other')]
    [string]$Harness = 'antigravity',
    [string]$CustomPath = '',
    [double]$Primary5hBudget = 5000000,
    [double]$PrimaryWeeklyBudget = 18500000,
    [double]$Secondary5hBudget = 5000000,
    [double]$SecondaryWeeklyBudget = 18500000
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$cacheDir = Join-Path $env:LOCALAPPDATA 'YASB\AiUsage'
$customConfigPath = Join-Path $cacheDir 'custom-harness.json'
$claudeUsageUrl = 'https://api.anthropic.com/api/oauth/usage'
$invariant = [Globalization.CultureInfo]::InvariantCulture

function New-EmptyBucket {
    return @{
        leftPercent  = 100
        usedWeighted = 0
        resetsAt     = 0
        inputTokens  = 0
        cacheTokens  = 0
        outputTokens = 0
    }
}

function Read-JsonFile($Path) {
    try {
        if ([IO.File]::Exists($Path)) {
            return ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path))
        }
    } catch {}
    return $null
}

function Save-JsonFile($Path, $Value) {
    $temp = Join-Path $cacheDir ([Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $null = [IO.Directory]::CreateDirectory($cacheDir)
        [IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $Value -Depth 12 -Compress))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } catch [IO.IOException] {
    } catch [UnauthorizedAccessException] {
    } finally {
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
}

function Expand-UserPath([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return '' }
    $p = $RawPath.Trim()
    if ($p.StartsWith('~/') -or $p.StartsWith('~\')) {
        $p = Join-Path $HOME $p.Substring(2)
    }
    return [Environment]::ExpandEnvironmentVariables($p)
}

function Parse-TimestampMs($Value) {
    if ($null -eq $Value) { return -1L }
    if ($Value -is [ValueType] -and $Value -isnot [bool]) {
        $num = [double]$Value
        if ($num -gt 1e12) { return [long]$num }
        if ($num -gt 1e9) { return [long]($num * 1000.0) }
        return -1L
    }
    $ts = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse([string]$Value, $invariant, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$ts)) {
        return $ts.ToUnixTimeMilliseconds()
    }
    return -1L
}

function Get-PropValue($Obj, [string[]]$Names, $Default = $null) {
    if ($null -eq $Obj) { return $Default }
    foreach ($n in $Names) {
        $prop = $Obj.PSObject.Properties[$n]
        if ($null -ne $prop -and $null -ne $prop.Value) {
            return $prop.Value
        }
    }
    return $Default
}

function Read-AntigravityEntries($Path, [long]$CutoffMs) {
    $entries = [Collections.Generic.List[object]]::new()
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch '"input_tokens"\s*:') { continue }
            try {
                $obj = ConvertFrom-Json -InputObject $line
                $ms = Parse-TimestampMs $obj.created_at
                if ($ms -lt $CutoffMs) { continue }

                $inTok = if ($null -ne $obj.input_tokens) { [long]$obj.input_tokens } else { 0L }
                $crTok = if ($null -ne $obj.cache_read_tokens) { [long]$obj.cache_read_tokens } else { 0L }
                $outTok = if ($null -ne $obj.output_tokens) { [long]$obj.output_tokens } else { 0L }
                $modelName = if ($obj.model -is [string]) { $obj.model } else { '' }
                $bucket = if ($modelName -match '(?i)claude|gpt|o1|o3|o4|anthropic|openai') { 'secondary' } else { 'primary' }
                $weight = [double]$inTok + (0.1 * [double]$crTok) + (4.0 * [double]$outTok)

                $entries.Add(@{
                    t   = $ms
                    b   = $bucket
                    in  = $inTok
                    cr  = $crTok
                    out = $outTok
                    w   = $weight
                })
            } catch {}
        }
    } finally {
        $reader.Dispose()
    }
    return ,$entries.ToArray()
}

function Read-ClaudeEntries($Path, [long]$CutoffMs) {
    $entries = [Collections.Generic.List[object]]::new()
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch '"usage"\s*:') { continue }
            try {
                $obj = ConvertFrom-Json -InputObject $line
                $usage = $obj.message.usage
                if ($null -eq $usage) { continue }
                $ms = Parse-TimestampMs $obj.timestamp
                if ($ms -lt $CutoffMs) { continue }

                $inTok = if ($null -ne $usage.input_tokens) { [long]$usage.input_tokens } else { 0L }
                $ccTok = if ($null -ne $usage.cache_creation_input_tokens) { [long]$usage.cache_creation_input_tokens } else { 0L }
                $crTok = if ($null -ne $usage.cache_read_input_tokens) { [long]$usage.cache_read_input_tokens } else { 0L }
                $outTok = if ($null -ne $usage.output_tokens) { [long]$usage.output_tokens } else { 0L }
                if (($inTok + $ccTok + $crTok + $outTok) -le 0) { continue }

                $totalIn = $inTok + $ccTok
                $modelName = if ($obj.message.model -is [string]) { $obj.message.model } else { '' }
                $bucket = if ($modelName -match '(?i)opus') { 'secondary' } else { 'primary' }
                $weight = [double]$totalIn + (0.1 * [double]$crTok) + (4.0 * [double]$outTok)

                $entries.Add(@{
                    t   = $ms
                    b   = $bucket
                    in  = $totalIn
                    cr  = $crTok
                    out = $outTok
                    w   = $weight
                })
            } catch {}
        }
    } finally {
        $reader.Dispose()
    }
    return ,$entries.ToArray()
}

function Read-CodexEntries($Path, [long]$CutoffMs) {
    $entries = [Collections.Generic.List[object]]::new()
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch 'token_count|input_tokens|prompt_tokens') { continue }
            try {
                $obj = ConvertFrom-Json -InputObject $line
                $ms = Parse-TimestampMs (Get-PropValue $obj @('timestamp', 'created_at', 'time'))
                if ($ms -lt $CutoffMs) { continue }

                $usage = $null
                if ($null -ne $obj.payload -and $null -ne $obj.payload.info -and $null -ne $obj.payload.info.last_token_usage) {
                    $usage = $obj.payload.info.last_token_usage
                } elseif ($null -ne $obj.usage) {
                    $usage = $obj.usage
                } elseif ($null -ne $obj.input_tokens -or $null -ne $obj.prompt_tokens) {
                    $usage = $obj
                }
                if ($null -eq $usage) { continue }

                $inTok = [long](Get-PropValue $usage @('input_tokens', 'prompt_tokens') 0L)
                $crTok = [long](Get-PropValue $usage @('cached_input_tokens', 'cache_read_tokens', 'cache_read_input_tokens') 0L)
                $outTok = [long](Get-PropValue $usage @('output_tokens', 'completion_tokens') 0L)
                if (($inTok + $crTok + $outTok) -le 0) { continue }

                $modelName = [string](Get-PropValue $obj @('model') '')
                if (-not $modelName -and $null -ne $obj.payload) {
                    $modelName = [string](Get-PropValue $obj.payload @('model') '')
                }
                $bucket = if ($modelName -match '(?i)mini|nano|spark') { 'secondary' } else { 'primary' }
                $weight = [double]$inTok + (0.1 * [double]$crTok) + (4.0 * [double]$outTok)

                $entries.Add(@{
                    t   = $ms
                    b   = $bucket
                    in  = $inTok
                    cr  = $crTok
                    out = $outTok
                    w   = $weight
                })
            } catch {}
        }
    } finally {
        $reader.Dispose()
    }
    return ,$entries.ToArray()
}

function Read-GenericEntries($Path, [long]$CutoffMs) {
    $entries = [Collections.Generic.List[object]]::new()
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch 'tokens') { continue }
            try {
                $obj = ConvertFrom-Json -InputObject $line
                $ms = Parse-TimestampMs (Get-PropValue $obj @('created_at', 'timestamp', 'time', 'date'))
                if ($ms -lt $CutoffMs) { continue }

                $usage = $obj
                if ($null -ne $obj.usage) { $usage = $obj.usage }
                elseif ($null -ne $obj.message -and $null -ne $obj.message.usage) { $usage = $obj.message.usage }

                $inTok = [long](Get-PropValue $usage @('input_tokens', 'prompt_tokens', 'inputTokens') 0L)
                $crTok = [long](Get-PropValue $usage @('cache_read_tokens', 'cache_read_input_tokens', 'cached_input_tokens', 'cacheTokens') 0L)
                $outTok = [long](Get-PropValue $usage @('output_tokens', 'completion_tokens', 'outputTokens') 0L)
                if (($inTok + $crTok + $outTok) -le 0) { continue }

                $weight = [double]$inTok + (0.1 * [double]$crTok) + (4.0 * [double]$outTok)
                $entries.Add(@{
                    t   = $ms
                    b   = 'primary'
                    in  = $inTok
                    cr  = $crTok
                    out = $outTok
                    w   = $weight
                })
            } catch {}
        }
    } finally {
        $reader.Dispose()
    }
    return ,$entries.ToArray()
}

function Get-WindowMetrics($Steps, [long]$DurationMs, [double]$Budget, [long]$NowMs) {
    if ($null -eq $Steps -or $Steps.Count -eq 0) {
        return New-EmptyBucket
    }

    $sorted = $Steps | Sort-Object -Property t
    [long]$winStart = -1
    [double]$used = 0
    [long]$sumIn = 0
    [long]$sumCr = 0
    [long]$sumOut = 0

    foreach ($s in $sorted) {
        [long]$t = [long]$s.t
        if ($winStart -lt 0 -or $t -ge ($winStart + $DurationMs)) {
            $winStart = $t
            $used = 0
            $sumIn = 0
            $sumCr = 0
            $sumOut = 0
        }
        $used += [double]$s.w
        $sumIn += [long]$s.in
        $sumCr += [long]$s.cr
        $sumOut += [long]$s.out
    }

    if ($winStart -lt 0 -or $NowMs -ge ($winStart + $DurationMs)) {
        return New-EmptyBucket
    }

    $pctUsed = if ($Budget -gt 0) { [Math]::Min(100.0, ($used / $Budget) * 100.0) } else { 0.0 }
    $left = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100.0 - $pctUsed)))
    return @{
        leftPercent  = $left
        usedWeighted = [long][Math]::Round($used)
        resetsAt     = [long]($winStart + $DurationMs)
        inputTokens  = $sumIn
        cacheTokens  = $sumCr
        outputTokens = $sumOut
    }
}

function Collect-CachedSteps([string]$CacheName, [string[]]$Files, [scriptblock]$ReaderFn, [long]$CutoffMs, [datetime]$CutoffUtc) {
    $cacheFile = Join-Path $cacheDir $CacheName
    $cache = Read-JsonFile $cacheFile
    $known = @{}
    if ($null -ne $cache -and $cache.version -eq 1 -and $null -ne $cache.files) {
        foreach ($rec in $cache.files) {
            if ($rec.path) { $known[[string]$rec.path] = $rec }
        }
    }

    $nextFiles = [Collections.Generic.List[object]]::new()
    $primarySteps = [Collections.Generic.List[object]]::new()
    $secondarySteps = [Collections.Generic.List[object]]::new()
    $changed = $false

    foreach ($logPath in $Files) {
        try {
            if (-not [IO.File]::Exists($logPath)) { continue }
            $info = [IO.FileInfo]::new($logPath)
            if ($info.LastWriteTimeUtc -lt $CutoffUtc) { continue }

            $stamp = $info.LastWriteTimeUtc.Ticks
            $size = $info.Length
            $rec = $known[$logPath]
            if ($null -eq $rec -or [long]$rec.stamp -ne $stamp -or [long]$rec.size -ne $size) {
                $rows = & $ReaderFn $logPath $CutoffMs
                $rec = @{
                    path  = $logPath
                    stamp = $stamp
                    size  = $size
                    rows  = $rows
                }
                $changed = $true
            }

            $nextFiles.Add($rec)
            foreach ($row in $rec.rows) {
                if ([long]$row.t -lt $CutoffMs) { continue }
                if ($row.b -eq 'secondary') { $secondarySteps.Add($row) }
                else { $primarySteps.Add($row) }
            }
        } catch {
            continue
        }
    }

    if ($changed -or $nextFiles.Count -ne $known.Count) {
        Save-JsonFile $cacheFile @{
            version = 1
            files   = $nextFiles.ToArray()
        }
    }

    return @{
        primary   = $primarySteps
        secondary = $secondarySteps
    }
}

function Get-ClaudeOAuthLimits([string]$ClaudeHome, [long]$NowMs, [int]$CacheTtlMs = 120000) {
    $ownCache = Join-Path $cacheDir 'claude-limits.json'
    $extCache = Join-Path $env:LOCALAPPDATA 'YASB\ClaudeUsage\limits.json'

    $cached = Read-JsonFile $ownCache
    if ($null -eq $cached) { $cached = Read-JsonFile $extCache }
    if ($null -ne $cached -and $null -ne $cached.limits -and $cached.fetchedAt) {
        $age = $NowMs - [long]$cached.fetchedAt
        if ($age -ge 0 -and $age -lt $CacheTtlMs) {
            return $cached.limits
        }
    }

    $credPath = Join-Path $ClaudeHome '.credentials.json'
    $cred = Read-JsonFile $credPath
    $auth = if ($null -ne $cred) { $cred.claudeAiOauth } else { $null }
    if ($null -eq $auth -or $auth.accessToken -isnot [string] -or -not $auth.accessToken.Trim()) {
        if ($null -ne $cached -and $null -ne $cached.limits) { return $cached.limits }
        return $null
    }
    if ($auth.expiresAt -is [ValueType] -and $auth.expiresAt -isnot [bool] -and [long]$auth.expiresAt -le $NowMs) {
        if ($null -ne $cached -and $null -ne $cached.limits) { return $cached.limits }
        return $null
    }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $reply = Invoke-RestMethod -Uri $claudeUsageUrl -Headers @{
            Authorization    = 'Bearer ' + $auth.accessToken.Trim()
            'anthropic-beta' = 'oauth-2025-04-20'
        } -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 10

        $limits = [Collections.Generic.List[object]]::new()
        foreach ($pair in @(@('five_hour', $reply.five_hour), @('seven_day', $reply.seven_day))) {
            $entry = $pair[1]
            if ($null -eq $entry) { continue }
            $pct = if ($null -ne $entry.utilization) { $entry.utilization } else { $entry.percent }
            if ($pct -isnot [ValueType] -or $pct -is [bool]) { continue }
            $rMs = Parse-TimestampMs $entry.resets_at
            $limits.Add(@{
                key      = $pair[0]
                percent  = [double]$pct
                resetsAt = if ($rMs -gt 0) { $rMs } else { 0L }
            })
        }
        $limitsArr = $limits.ToArray()
        Save-JsonFile $ownCache @{ limits = $limitsArr; fetchedAt = $NowMs }
        return $limitsArr
    } catch {
        if ($null -ne $cached -and $null -ne $cached.limits) { return $cached.limits }
        return $null
    }
}

function Get-AntigravityCliLimits([long]$NowMs, [int]$CacheTtlMs = 120000) {
    $cachePath = Join-Path $cacheDir 'agy-limits.json'
    $cached = Read-JsonFile $cachePath
    if ($null -ne $cached -and $null -ne $cached.data -and $cached.fetchedAt) {
        $age = $NowMs - [long]$cached.fetchedAt
        if ($age -ge 0 -and $age -lt $CacheTtlMs) {
            return $cached.data
        }
    }

    $agyExe = $null
    $cmd = Get-Command 'agy' -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.Source) {
        $agyExe = $cmd.Source
    } else {
        foreach ($cand in @(
            (Join-Path $HOME '.gemini\bin\agy.exe'),
            (Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe')
        )) {
            if ([IO.File]::Exists($cand)) { $agyExe = $cand; break }
        }
    }

    if (-not $agyExe) {
        if ($null -ne $cached -and $null -ne $cached.data) { return $cached.data }
        return $null
    }

    try {
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $agyExe
        $psi.Arguments = 'usage --json'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8

        $proc = [Diagnostics.Process]::Start($psi)
        if ($null -eq $proc) { throw 'Failed to start agy' }
        try {
            $errTask = $proc.StandardError.ReadToEndAsync()
            $raw = $proc.StandardOutput.ReadToEnd()
            if (-not $proc.WaitForExit(15000)) {
                try { $proc.Kill() } catch {}
                throw 'agy timed out'
            }
            $null = $errTask.GetAwaiter().GetResult()
        } finally {
            $proc.Dispose()
        }

        if (-not $raw) { throw 'Empty output' }
        $parsed = ConvertFrom-Json -InputObject $raw
        if ($parsed.status -ne 'SUCCESS' -or $null -eq $parsed.command -or $null -eq $parsed.command.data) {
            throw 'Invalid status'
        }
        Save-JsonFile $cachePath @{ data = $parsed.command.data; fetchedAt = $NowMs }
        return $parsed.command.data
    } catch {
        if ($null -ne $cached -and $null -ne $cached.data) { return $cached.data }
        return $null
    }
}

function Get-CodexLatestRateLimits([string[]]$Files) {
    $latestFile = $null
    $latestTime = [datetime]::MinValue
    foreach ($f in $Files) {
        try {
            if (-not [IO.File]::Exists($f)) { continue }
            $info = [IO.FileInfo]::new($f)
            if ($info.LastWriteTimeUtc -gt $latestTime) {
                $latestTime = $info.LastWriteTimeUtc
                $latestFile = $f
            }
        } catch {}
    }
    if (-not $latestFile) { return $null }

    $lastLimits = $null
    try {
        $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        $stream = [IO.File]::Open($latestFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if ($line -notmatch '"rate_limits"\s*:') { continue }
                try {
                    $obj = ConvertFrom-Json -InputObject $line
                    if ($null -ne $obj.payload -and $null -ne $obj.payload.rate_limits) {
                        $lastLimits = $obj.payload.rate_limits
                    } elseif ($null -ne $obj.rate_limits) {
                        $lastLimits = $obj.rate_limits
                    }
                } catch {}
            }
        } finally {
            $reader.Dispose()
        }
    } catch {}
    return $lastLimits
}

try {
    $nowDto = [DateTimeOffset]::UtcNow
    [long]$nowMs = $nowDto.ToUnixTimeMilliseconds()
    [long]$cutoff15dMs = $nowDto.AddDays(-15).ToUnixTimeMilliseconds()
    $cutoff15dUtc = $nowDto.AddDays(-15).UtcDateTime
    [long]$ms5h = 18000000
    [long]$ms7d = 604800000

    $configured = $true
    $isExact = $false
    $sourcePath = ''
    $primaryTitle = 'Primary Models'
    $secondaryTitle = 'Other Models'
    $p5Budget = $Primary5hBudget
    $pWBudget = $PrimaryWeeklyBudget
    $s5Budget = $Secondary5hBudget
    $sWBudget = $SecondaryWeeklyBudget

    $primarySteps = [Collections.Generic.List[object]]::new()
    $secondarySteps = [Collections.Generic.List[object]]::new()

    if ($Harness -eq 'antigravity') {
        $primaryTitle = 'Gemini Models'
        $secondaryTitle = 'Claude and GPT models'
        $brainDir = Join-Path $HOME '.gemini\antigravity\brain'
        $sourcePath = $brainDir
        $files = @()
        if (Test-Path -LiteralPath $brainDir -ErrorAction SilentlyContinue) {
            $files = @(Get-ChildItem -LiteralPath $brainDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                Join-Path $_.FullName '.system_generated\logs\transcript.jsonl'
            })
        }
        $res = Collect-CachedSteps 'cache-antigravity.json' $files ${function:Read-AntigravityEntries} $cutoff15dMs $cutoff15dUtc
        $primarySteps = $res.primary
        $secondarySteps = $res.secondary
    } elseif ($Harness -eq 'claude') {
        $primaryTitle = 'Sonnet & Haiku'
        $secondaryTitle = 'Opus'
        $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
        $projectsDir = Join-Path $claudeHome 'projects'
        $sourcePath = $projectsDir
        $files = @()
        if (Test-Path -LiteralPath $projectsDir -ErrorAction SilentlyContinue) {
            $files = @(Get-ChildItem -LiteralPath $projectsDir -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
        }
        $res = Collect-CachedSteps 'cache-claude.json' $files ${function:Read-ClaudeEntries} $cutoff15dMs $cutoff15dUtc
        $primarySteps = $res.primary
        $secondarySteps = $res.secondary
    } elseif ($Harness -eq 'codex') {
        $primaryTitle = 'Codex Models'
        $secondaryTitle = 'Mini & Spark'
        $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
        $sessionsDir = Join-Path $codexHome 'sessions'
        $sourcePath = $sessionsDir
        $files = @()
        if (Test-Path -LiteralPath $sessionsDir -ErrorAction SilentlyContinue) {
            $files = @(Get-ChildItem -LiteralPath $sessionsDir -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
        }
        $res = Collect-CachedSteps 'cache-codex.json' $files ${function:Read-CodexEntries} $cutoff15dMs $cutoff15dUtc
        $primarySteps = $res.primary
        $secondarySteps = $res.secondary
    } else {
        $customCfg = Read-JsonFile $customConfigPath
        $rawPath = $CustomPath
        if (-not $rawPath -and $null -ne $customCfg -and $customCfg.logPath) {
            $rawPath = [string]$customCfg.logPath
        }
        $sourcePath = Expand-UserPath $rawPath
        if ($null -ne $customCfg) {
            if ($customCfg.name) {
                $primaryTitle = [string]$customCfg.name
            } elseif ($customCfg.primaryTitle) {
                $primaryTitle = [string]$customCfg.primaryTitle
            }
            if ($customCfg.secondaryTitle) { $secondaryTitle = [string]$customCfg.secondaryTitle }
            if ($customCfg.primary5hBudget) { $p5Budget = [double]$customCfg.primary5hBudget }
            if ($customCfg.primaryWeeklyBudget) { $pWBudget = [double]$customCfg.primaryWeeklyBudget }
            if ($customCfg.secondary5hBudget) { $s5Budget = [double]$customCfg.secondary5hBudget }
            if ($customCfg.secondaryWeeklyBudget) { $sWBudget = [double]$customCfg.secondaryWeeklyBudget }
        }

        if ([string]::IsNullOrWhiteSpace($sourcePath)) {
            $configured = $false
        } else {
            $files = @()
            if (Test-Path -LiteralPath $sourcePath -PathType Leaf -ErrorAction SilentlyContinue) {
                $files = @($sourcePath)
            } elseif (Test-Path -LiteralPath $sourcePath -PathType Container -ErrorAction SilentlyContinue) {
                $files = @(Get-ChildItem -LiteralPath $sourcePath -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            }
            $res = Collect-CachedSteps 'cache-other.json' $files ${function:Read-GenericEntries} $cutoff15dMs $cutoff15dUtc
            $primarySteps = $res.primary
            $secondarySteps = $res.secondary
        }
    }

    $primaryWeekly = Get-WindowMetrics $primarySteps $ms7d $pWBudget $nowMs
    $primary5h = Get-WindowMetrics $primarySteps $ms5h $p5Budget $nowMs
    $secondaryWeekly = Get-WindowMetrics $secondarySteps $ms7d $sWBudget $nowMs
    $secondary5h = Get-WindowMetrics $secondarySteps $ms5h $s5Budget $nowMs

    if ($Harness -eq 'claude') {
        $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
        $limits = Get-ClaudeOAuthLimits $claudeHome $nowMs
        if ($null -ne $limits) {
            foreach ($lim in $limits) {
                if ($null -eq $lim -or $null -eq $lim.resetsAt) { continue }
                [long]$rAt = [long]$lim.resetsAt
                if ($rAt -le $nowMs) { continue }
                $cLeft = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100.0 - [double]$lim.percent)))
                if ($lim.key -eq 'five_hour') {
                    $primary5h.leftPercent = $cLeft
                    $primary5h.resetsAt = $rAt
                    $isExact = $true
                } elseif ($lim.key -eq 'seven_day') {
                    $primaryWeekly.leftPercent = $cLeft
                    $primaryWeekly.resetsAt = $rAt
                    $isExact = $true
                }
            }
        }
    } elseif ($Harness -eq 'codex' -and $files.Count -gt 0) {
        $rl = Get-CodexLatestRateLimits $files
        if ($null -ne $rl) {
            if ($null -ne $rl.primary -and $null -ne $rl.primary.used_percent) {
                $rAt = Parse-TimestampMs $rl.primary.resets_at
                if ($rAt -gt $nowMs) {
                    $primary5h.leftPercent = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100.0 - [double]$rl.primary.used_percent)))
                    $primary5h.resetsAt = $rAt
                    $isExact = $true
                }
            }
            if ($null -ne $rl.secondary -and $null -ne $rl.secondary.used_percent) {
                $rAt = Parse-TimestampMs $rl.secondary.resets_at
                if ($rAt -gt $nowMs) {
                    $primaryWeekly.leftPercent = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100.0 - [double]$rl.secondary.used_percent)))
                    $primaryWeekly.resetsAt = $rAt
                    $isExact = $true
                }
            }
        }
    } elseif ($Harness -eq 'antigravity') {
        $agyData = Get-AntigravityCliLimits $nowMs
        if ($null -ne $agyData -and $null -ne $agyData.groups -and $agyData.groups.Count -ge 1) {
            $g0 = $agyData.groups[0]
            if ($g0.name) { $primaryTitle = [string]$g0.name }
            foreach ($b in $g0.buckets) {
                $pct = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round([double]$b.remaining_fraction * 100.0)))
                $rMs = Parse-TimestampMs $b.reset_time
                $resAt = if ($rMs -gt $nowMs) { $rMs } else { 0L }
                if ($b.window -eq 'weekly') {
                    $primaryWeekly.leftPercent = $pct
                    $primaryWeekly.resetsAt = $resAt
                    $isExact = $true
                } elseif ($b.window -eq '5h') {
                    $primary5h.leftPercent = $pct
                    $primary5h.resetsAt = $resAt
                    $isExact = $true
                }
            }
            if ($agyData.groups.Count -ge 2) {
                $g1 = $agyData.groups[1]
                if ($g1.name) { $secondaryTitle = [string]$g1.name }
                foreach ($b in $g1.buckets) {
                    $pct = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round([double]$b.remaining_fraction * 100.0)))
                    $rMs = Parse-TimestampMs $b.reset_time
                    $resAt = if ($rMs -gt $nowMs) { $rMs } else { 0L }
                    if ($b.window -eq 'weekly') {
                        $secondaryWeekly.leftPercent = $pct
                        $secondaryWeekly.resetsAt = $resAt
                    } elseif ($b.window -eq '5h') {
                        $secondary5h.leftPercent = $pct
                        $secondary5h.resetsAt = $resAt
                    }
                }
            }
        } else {
            $claudeLimitsPath = Join-Path $env:LOCALAPPDATA 'YASB\ClaudeUsage\limits.json'
            $claudeCache = Read-JsonFile $claudeLimitsPath
            if ($null -ne $claudeCache -and $null -ne $claudeCache.limits) {
                foreach ($lim in $claudeCache.limits) {
                    if ($null -eq $lim -or $null -eq $lim.resetsAt) { continue }
                    [long]$rAt = [long]$lim.resetsAt
                    if ($rAt -le $nowMs) { continue }
                    $cLeft = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100.0 - [double]$lim.percent)))
                    if ($lim.key -eq 'five_hour' -and $cLeft -lt $secondary5h.leftPercent) {
                        $secondary5h.leftPercent = $cLeft
                        $secondary5h.resetsAt = $rAt
                    } elseif ($lim.key -eq 'seven_day' -and $cLeft -lt $secondaryWeekly.leftPercent) {
                        $secondaryWeekly.leftPercent = $cLeft
                        $secondaryWeekly.resetsAt = $rAt
                    }
                }
            }
        }
    }

    $output = @{
        harness        = $Harness
        configured     = $configured
        exact          = $isExact
        sourcePath     = $sourcePath
        primaryTitle   = $primaryTitle
        secondaryTitle = $secondaryTitle
        primary        = @{
            weekly   = $primaryWeekly
            fiveHour = $primary5h
        }
        secondary      = @{
            weekly   = $secondaryWeekly
            fiveHour = $secondary5h
        }
        updatedAt      = $nowMs
    }
    ConvertTo-Json -InputObject $output -Depth 8 -Compress
} catch {
    $fallbackEmpty = New-EmptyBucket
    ConvertTo-Json -InputObject @{
        harness        = $Harness
        configured     = $true
        exact          = $false
        sourcePath     = ''
        primaryTitle   = 'Primary Models'
        secondaryTitle = 'Other Models'
        primary        = @{ weekly = $fallbackEmpty; fiveHour = $fallbackEmpty }
        secondary      = @{ weekly = $fallbackEmpty; fiveHour = $fallbackEmpty }
        updatedAt      = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    } -Depth 8 -Compress
}
