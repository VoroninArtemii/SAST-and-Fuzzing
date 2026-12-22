param(
    [string]$OutputDir = ''
)

$ErrorActionPreference = 'Stop'

$exp = $PSScriptRoot
$repo = Split-Path -Parent $exp
$rules = Join-Path $repo 'semgrep-rules.json'
$image = 'semgrep/semgrep:1.189.0'

if (-not (Test-Path -LiteralPath $rules)) {
    throw "semgrep-rules.json not found: $rules"
}

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $exp 'semgrep'
}
elseif (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $exp $OutputDir
}
$output = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Path $output -Force | Out-Null

if (-not $output.StartsWith($exp + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must be inside $exp so the container can see it"
}
$relOut = $output.Substring($exp.Length) -replace '^[\\/]+', '' -replace '\\', '/'
$containerOut = "/src/experiments/$relOut"

$targets = @(
    [pscustomobject]@{
        Name   = 'cjson'
        Source = 'cJSON'
        Report = 'cjson-local-report.json'
    },
    [pscustomobject]@{
        Name   = 'inih'
        Source = 'inih'
        Report = 'inih-local-report.json'
    }
)

$backup = $null
if ($output -eq (Join-Path $exp 'semgrep')) {
    $existing = @($targets | Where-Object { Test-Path -LiteralPath (Join-Path $output $_.Report) })
    if ($existing.Count -gt 0) {
        $backup = Join-Path $output ('backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Path $backup -Force | Out-Null
        foreach ($target in $existing) {
            Copy-Item -LiteralPath (Join-Path $output $target.Report) -Destination (Join-Path $backup $target.Report)
        }
        Write-Host "Backup: $backup"
    }
}

$manifestTargets = @()
foreach ($target in $targets) {
    $targetOut = Join-Path $output $target.Report
    $containerReport = "$containerOut/$($target.Report)"

    Write-Host "=== semgrep: $($target.Name) ==="
    docker run --rm `
        --mount "type=bind,source=$repo,target=/src" `
        --workdir "/src/experiments/$($target.Source)" `
        $image semgrep scan --config /src/semgrep-rules.json --json --quiet -o $containerReport .
    if ($LASTEXITCODE -ne 0) {
        throw "semgrep failed for $($target.Name) with exit code $LASTEXITCODE"
    }
    if (-not (Test-Path -LiteralPath $targetOut)) {
        throw "semgrep report not found: $targetOut"
    }

    $report = Get-Content -LiteralPath $targetOut -Raw | ConvertFrom-Json
    $count = @($report.results).Count
    Write-Host "$($target.Name): $count findings"

    $manifestTargets += [ordered]@{
        name     = $target.Name
        source   = "experiments/$($target.Source)"
        report   = "experiments/$relOut/$($target.Report)"
        findings = $count
    }
}

$backupRel = $null
if ($backup) {
    $backupRel = "experiments/$relOut/$([System.IO.Path]::GetFileName($backup))"
}

$manifest = [ordered]@{
    created       = (Get-Date).ToString('o')
    semgrep_image = $image
    rules         = 'semgrep-rules.json'
    rules_sha256  = (Get-FileHash -LiteralPath $rules -Algorithm SHA256).Hash
    output        = "experiments/$relOut"
    backup        = $backupRel
    targets       = $manifestTargets
}
[System.IO.File]::WriteAllText(
    (Join-Path $output 'semgrep-manifest.json'),
    ($manifest | ConvertTo-Json -Depth 10) + "`n",
    [System.Text.UTF8Encoding]::new($false)
)

Write-Host "Results: $output"
