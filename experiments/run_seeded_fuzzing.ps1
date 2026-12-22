param(
    [int]$Duration = 180,
    [int]$AflSeed = 1001,
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'

$exp  = $PSScriptRoot
$repo = Split-Path -Parent $exp
$image = 'aflplusplus/aflplusplus:latest'

$targets = @(
    [pscustomobject]@{
        Name       = 'cjson'
        Source     = 'cJSON'
        Report     = Join-Path $exp 'semgrep\cjson-local-report.json'
        ReportName = 'cjson-local-report.json'
    },
    [pscustomobject]@{
        Name       = 'inih'
        Source     = 'inih'
        Report     = Join-Path $exp 'semgrep\inih-local-report.json'
        ReportName = 'inih-local-report.json'
    }
)

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $run = 'afl-seeded-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $OutDir = Join-Path $exp "out\$run"
}
elseif (-not [System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir = Join-Path $exp $OutDir
}
$out = [System.IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $out -Force | Out-Null

if (-not $out.StartsWith($exp + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutDir must be inside $exp so the container can see it"
}
$rel = $out.Substring($exp.Length) -replace '^[\\/]+', '' -replace '\\', '/'
$containerOut = "/work/$rel"

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

foreach ($target in $targets) {
    if (-not (Test-Path -LiteralPath $target.Report)) {
        throw "SAST report not found: $($target.Report)"
    }
    Copy-Item -LiteralPath $target.Report -Destination (Join-Path $out "$($target.Name)-semgrep-report.json") -Force
}

$sastManifest = Join-Path $exp 'semgrep\semgrep-manifest.json'
$sastManifestRel = $null
if (Test-Path -LiteralPath $sastManifest) {
    Copy-Item -LiteralPath $sastManifest -Destination (Join-Path $out 'sast-manifest.json') -Force
    $sastManifestRel = 'sast-manifest.json'
}

$generator = Join-Path $repo 'seed_generator.py'
if (-not (Test-Path -LiteralPath $generator)) {
    throw "seed_generator.py not found: $generator"
}
Copy-Item -LiteralPath $generator -Destination (Join-Path $out 'seed_generator.py') -Force
$generatorHash = (Get-FileHash -LiteralPath $generator -Algorithm SHA256).Hash

$manifest = [ordered]@{
    mode                  = 'seeded'
    created               = (Get-Date).ToString('o')
    duration_sec          = $Duration
    afl_seed              = $AflSeed
    afl_image             = $image
    harness_dir           = 'experiments/harness'
    seed_generator        = 'seed_generator.py'
    seed_generator_sha256 = $generatorHash
    sast_manifest         = $sastManifestRel
    targets               = @($targets | ForEach-Object {
        [ordered]@{
            name        = $_.Name
            source      = "experiments/$($_.Source)"
            sast_report = "experiments/semgrep/$($_.ReportName)"
        }
    })
}
[System.IO.File]::WriteAllText(
    (Join-Path $out 'manifest.json'),
    ($manifest | ConvertTo-Json -Depth 10) + "`n",
    $utf8NoBom
)

$runner = @'
#!/usr/bin/env bash
set -euo pipefail

out="$1"
duration="${2:-180}"
afl_seed="${3:-1001}"
tmp="$(mktemp -d)"

export AFL_NO_UI=1
export AFL_SKIP_CPUFREQ=1
export AFL_I_DONT_CARE_ABOUT_MISSING_CRASHES=1
export AFL_USE_ASAN=1
export ASAN_OPTIONS=abort_on_error=1:symbolize=0:detect_leaks=0

echo "=== build ==="
make CC=afl-clang-fast OUT="$tmp/bin" \
    CFLAGS='-std=c99 -O1 -g -Wall -Wextra' \
    2>&1 | tee "$out/build.log"

printf '"target","seed_count"\n' > "$out/seeds.csv"
failed=0

for target in cjson inih; do
    case "$target" in
        cjson) srcdir="/work/cJSON" ;;
        inih)  srcdir="/work/inih" ;;
        *) echo "unknown target: $target" >&2; failed=1; continue ;;
    esac

    echo "=== $target: ${duration} seconds (seeded) ==="
    dest="$out/$target"
    mkdir -p "$dest"

    # Work on a copy so seed_generator.py never writes into the experiment sources.
    stage="$(mktemp -d)"
    cp -a "$srcdir/." "$stage/"
    rm -rf "$stage/.git"

    report="$out/$target-semgrep-report.json"
    if [[ ! -f "$report" ]]; then
        echo "missing SAST report: $report" | tee "$dest/seedgen-error.txt" >&2
        failed=1
        rm -rf "$stage"
        continue
    fi

    # Reports were produced on Windows; semgrep paths need POSIX separators here.
    python3 - "$report" "$stage/semgrep-report.json" <<'PY'
import json
import sys

src, dst = sys.argv[1], sys.argv[2]
with open(src, encoding="utf-8", errors="replace") as handle:
    report = json.load(handle)
for result in report.get("results", []):
    result["path"] = result.get("path", "").replace("\\", "/")
with open(dst, "w", encoding="utf-8") as handle:
    json.dump(report, handle)
PY

    seedgen_status=0
    ( cd "$stage" && python3 "$out/seed_generator.py" ) > "$dest/seedgen.log" 2>&1 || seedgen_status=$?
    if [[ "$seedgen_status" -ne 0 ]]; then
        echo "seed_generator.py failed for $target (exit $seedgen_status); see $dest/seedgen.log" | tee "$dest/seedgen-error.txt" >&2
        failed=1
        rm -rf "$stage"
        continue
    fi

    seed_dir="$stage/generated_seeds"
    seed_count=0
    if [[ -d "$seed_dir" ]]; then
        seed_count="$(find "$seed_dir" -type f | wc -l | tr -d '[:space:]')"
    fi
    printf '%s\n' "$seed_count" > "$dest/seed-count.txt"
    printf '"%s","%s"\n' "$target" "$seed_count" >> "$out/seeds.csv"

    if [[ "$seed_count" -eq 0 ]]; then
        echo "seed_generator.py produced no seeds for $target; AFL cannot start; see $dest/seedgen.log" | tee "$dest/seedgen-error.txt" >&2
        failed=1
        rm -rf "$stage"
        continue
    fi

    mkdir -p "$dest/seeds"
    cp -a "$seed_dir/." "$dest/seeds/"

    status=0
    afl-fuzz -V "$duration" -m none -s "$afl_seed" \
        -i "$seed_dir" -o "$tmp/$target" \
        -- "$tmp/bin/$target-target" @@ \
        > "$dest/afl.log" 2>&1 || status=$?
    printf '%s\n' "$status" > "$dest/exit-code.txt"

    stats="$(find "$tmp/$target" -type f -name fuzzer_stats -print -quit 2>/dev/null || true)"
    if [[ -n "$stats" ]]; then
        cp "$stats" "$dest/fuzzer_stats"
        plot="$(dirname "$stats")/plot_data"
        if [[ -f "$plot" ]]; then
            cp "$plot" "$dest/plot_data"
        fi
    else
        echo "No fuzzer_stats for $target; check $dest/afl.log" >&2
        failed=1
    fi

    if (( status != 0 )); then
        echo "AFL++ exit code for $target: $status" >&2
        failed=1
    fi

    rm -rf "$stage"
done

{
    printf '"target","mode","afl_version","run_time_sec","execs_done","execs_per_sec","edges_found","total_edges","bitmap_cvg","corpus_count","saved_crashes","saved_hangs"\n'
    for target in cjson inih; do
        stats="$out/$target/fuzzer_stats"
        [[ -f "$stats" ]] || continue
        field() { awk -F': *' -v key="$1" '{ name=$1; gsub(/[[:space:]]+$/, "", name); if (name == key) { print $2; exit } }' "$stats"; }
        printf '"%s","seeded","%s","%s","%s","%s","%s","%s","%s","%s","%s","%s"\n' \
            "$target" \
            "$(field afl_version)" \
            "$(field run_time)" \
            "$(field execs_done)" \
            "$(field execs_per_sec)" \
            "$(field edges_found)" \
            "$(field total_edges)" \
            "$(field bitmap_cvg)" \
            "$(field corpus_count)" \
            "$(field saved_crashes)" \
            "$(field saved_hangs)"
    done
} > "$out/results.csv"

exit "$failed"
'@

$scriptPath = Join-Path $out 'run.sh'
[System.IO.File]::WriteAllText(
    $scriptPath,
    ($runner -replace "`r`n", "`n") + "`n",
    $utf8NoBom
)

$mount = "type=bind,source=$exp,target=/work"
docker run --rm --mount $mount --workdir /work/harness `
    --entrypoint /bin/bash $image "$containerOut/run.sh" "$containerOut" "$Duration" "$AflSeed"

$dockerExit = $LASTEXITCODE
Write-Host "Results: $out"
if ($dockerExit -ne 0) {
    Write-Warning "Exit code: $dockerExit. Check build.log, seedgen.log, seedgen-error.txt and afl.log in $out."
}
exit $dockerExit
