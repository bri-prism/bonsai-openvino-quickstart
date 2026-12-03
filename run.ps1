<#
.SYNOPSIS
  One-command test of a Prism OpenVINO release on an Intel GPU (Windows x64).

.DESCRIPTION
  Downloads a Prism OpenVINO release (wheels), creates a Python 3.12 virtual environment, downloads a Ternary
  Bonsai GGUF, runs OpenVINO GenAI on the GPU with greedy decoding on fixed prompts, and writes a report to paste
  back. Re-running reuses everything already downloaded.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File run.ps1
  powershell -ExecutionPolicy Bypass -File run.ps1 -Model 2-27B-PQ2_0 -Device GPU.1
#>
param(
    [ValidateSet('2.5-27B-PQ2_0', '2-27B-PQ2_0', '2-9B-PQ2_0', '2-4B-PQ2_0')]
    [string] $Model = '2.5-27B-PQ2_0',
    [string] $Device = 'GPU',
    [string] $Tag = 'latest',
    [string] $Repo = 'bri-prism/bonsai-openvino-quickstart',
    [int] $MaxNewTokens = 256,
    [string] $Python = '',
    [string] $Dir = "$PSScriptRoot\work"
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# model files and SHA-256 from Hugging Face (prism-ml); PQ2_0 is the 2-bit layout the GPU ternary kernels read
$models = @{
    '2.5-27B-PQ2_0' = @('prism-ml/Ternary-Bonsai-2.5-27B-gguf', 'Ternary-Bonsai-2.5-27B-PQ2_0.gguf', '103a11c94324029d8bae3f8152f30bba414730064cfb77438f8589db72e1aa85')
    '2-27B-PQ2_0'   = @('prism-ml/Ternary-Bonsai-2-27B-gguf',   'Ternary-Bonsai-2-27B-PQ2_0.gguf',   '3907dc1658db1f78a9826bf8d5bcb8dc65db0d466388937af57f2294fae62ec1')
    '2-9B-PQ2_0'    = @('prism-ml/Ternary-Bonsai-2-9B-gguf',    'Ternary-Bonsai-2-9B-PQ2_0.gguf',    '7a89ab48f5038c704480f60781f9b8d4035351f5f6beb7d11fad80001fde23f9')
    '2-4B-PQ2_0'    = @('prism-ml/Ternary-Bonsai-2-4B-gguf',    'Ternary-Bonsai-2-4B-PQ2_0.gguf',    'd406b1e912c0d2a4c124ad10bf38a76ae662fdc4d24b176451403dc7b7f30409')
}
$hfRepo, $file, $sha = $models[$Model]
New-Item -ItemType Directory -Force -Path $Dir, "$Dir\models", "$Dir\results", "$Dir\wheels" | Out-Null
$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = "$Dir\results\report-$stamp.md"
$log    = New-Object System.Collections.Generic.List[string]
function Say([string] $s) { Write-Host $s; $log.Add($s) }
function Get-File([string] $url, [string] $dest) {
    # curl.exe ships with Windows 10+; resume and retry because large downloads can drop mid-transfer
    & curl.exe -fsSL --retry 8 --retry-delay 5 --retry-all-errors -C - -o "$dest.part" $url
    if ($LASTEXITCODE -ne 0) { throw "download failed ($LASTEXITCODE): $url" }
    Move-Item -Force "$dest.part" $dest
}

# 1. release wheels (gh is used when installed and logged in; plain HTTPS otherwise)
$gh = Get-Command gh -ErrorAction SilentlyContinue
if ($gh) { & gh auth status *> $null; if ($LASTEXITCODE -ne 0) { $gh = $null } }   # a logged-out gh cannot list releases
if ($gh) {
    if ($Tag -eq 'latest') { $Tag = (& gh release list -R $Repo --limit 30 --json tagName --jq '.[].tagName' | Where-Object { $_ -like 'prism-ov-2*' -and $_ -notlike '*-linux' } | Select-Object -First 1) }   # newest Windows Bonsai release (prism-ov-<date>-<sha>[-win]); skips Linux, GLM and tool releases
    if (-not $Tag) { throw "no Windows release found in $Repo" }
    if (-not (Get-ChildItem "$Dir\wheels\*win_amd64.whl" -ErrorAction SilentlyContinue)) {
        & gh release download $Tag -R $Repo -p '*win_amd64.whl' -p 'SHA256SUMS' -p 'MANIFEST.txt' -D "$Dir\wheels" --clobber
        if ($LASTEXITCODE -ne 0) { throw "gh release download failed (logged in? access to $Repo?)" }
    }
} else {
    $hdr = @{ 'User-Agent' = 'prism-ov-quickstart' }
    if ($Tag -eq 'latest') {
        # Windows and Linux are separate releases: take the newest Windows one, not GitHub's "latest"
        $all = Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/repos/$Repo/releases?per_page=30" -Headers $hdr
        $rel = $all | Where-Object { $_.tag_name -like 'prism-ov-2*' -and $_.tag_name -notlike '*-linux' } | Select-Object -First 1
        if (-not $rel) { throw "no Windows release found in $Repo" }
    } else {
        $rel = Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/repos/$Repo/releases/tags/$Tag" -Headers $hdr
    }
    $Tag = $rel.tag_name
    foreach ($a in $rel.assets | Where-Object { $_.name -like '*win_amd64.whl' -or $_.name -in 'SHA256SUMS', 'MANIFEST.txt' }) {
        if (-not (Test-Path "$Dir\wheels\$($a.name)")) { Get-File $a.browser_download_url "$Dir\wheels\$($a.name)" }
    }
}
foreach ($line in Get-Content "$Dir\wheels\SHA256SUMS") {
    $want, $name = $line -split '\s+', 2
    if ($name -like '*win_amd64.whl' -and (Test-Path "$Dir\wheels\$name")) {
        $got = (Get-FileHash -Algorithm SHA256 "$Dir\wheels\$name").Hash.ToLower()
        if ($got -ne $want) { throw "sha256 mismatch for $name" }
    }
}

# 2. Python 3.12 environment (the wheels are cp312)
function Test-Py312([string[]] $cmd) {
    try { $v = & $cmd[0] $cmd[1..9] -c 'import sys; print(sys.version_info[:2] == (3, 12))' 2>$null; return $v -eq 'True' } catch { return $false }
}
$py = $null
$cands = @(@('py', '-3.12'), @('python3.12'), @('python'))
if ($Python) { $cands = @(, @($Python)) + $cands }   # -Python <path to a 3.12 python.exe>
$uv = Get-Command uv -ErrorAction SilentlyContinue
if ($uv) {   # PS 5.1 + ErrorActionPreference Stop turns uv's stderr into a terminating error when no 3.12 is managed
    $found = $null
    try { $found = (& uv python find 3.12 2>$null) } catch { $found = $null }
    if ($found) { $cands += ,@($found) }
}
foreach ($p in @("$env:LOCALAPPDATA\Programs\Python\Python312\python.exe", "$env:ProgramFiles\Python312\python.exe")) { if (Test-Path $p) { $cands += ,@($p) } }
foreach ($cand in $cands) { if (Test-Py312 $cand) { $py = $cand; break } }
if (-not $py) {
    # No Python 3.12 on this machine: use a private copy of the official python.org build from NuGet. It is a plain
    # zip unpacked under work\, checked against a pinned SHA-256; nothing is installed system-wide.
    $pkg = "$Dir\python312"
    if (-not (Test-Path "$pkg\tools\python.exe")) {
        Write-Host "Python 3.12 not found; downloading a private copy into $pkg"
        Get-File 'https://www.nuget.org/api/v2/package/python/3.12.10' "$Dir\python312.zip"
        $got = (Get-FileHash -Algorithm SHA256 "$Dir\python312.zip").Hash.ToLower()
        if ($got -ne '0eb85c2dfccccf1b17352de4c397f69194035b7d37149eacc16f1147d93de3b8') { throw "sha256 mismatch for the Python 3.12.10 package: $got" }
        Expand-Archive "$Dir\python312.zip" $pkg -Force
    }
    if (Test-Py312 @("$pkg\tools\python.exe")) { $py = @("$pkg\tools\python.exe") }
}
if (-not $py) { throw 'Python 3.12 not found and the private copy did not work. Install it from https://www.python.org/downloads/ or pass -Python <path to python.exe>, then re-run.' }
foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    if (-not (Test-Path "$env:WINDIR\System32\$dll")) {
        throw "$dll is missing. Install the Microsoft Visual C++ Redistributable (x64): https://aka.ms/vs/17/release/vc_redist.x64.exe, then re-run."
    }
}
$venv = "$Dir\venv-$Tag"
if (-not (Test-Path "$venv\Scripts\python.exe")) {
    & $py[0] $py[1..9] -m venv $venv
    & "$venv\Scripts\python.exe" -m pip install -q --upgrade pip
    $wheels = Get-ChildItem "$Dir\wheels\*win_amd64.whl" | ForEach-Object FullName
    & "$venv\Scripts\python.exe" -m pip install -q $wheels
    if ($LASTEXITCODE -ne 0) { throw 'pip install of the release wheels failed' }
}
$vpy = "$venv\Scripts\python.exe"

# 3. model
$gguf = "$Dir\models\$file"
if (-not (Test-Path $gguf)) {
    Write-Host "downloading $file"
    Get-File "https://huggingface.co/$hfRepo/resolve/main/$file" $gguf
}
if ($sha -and (Get-FileHash -Algorithm SHA256 $gguf).Hash.ToLower() -ne $sha) { throw "sha256 mismatch for $file" }

# 4. system
$gpu = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'Intel' } | Select-Object -First 1
$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
$os  = (Get-CimInstance Win32_OperatingSystem).Caption
Say "# Prism OpenVINO on Intel: $Model"
Say ''
Say "- release: $Tag ($Repo)"
Say "- model: $file$(if ($sha) { " (sha256 $($sha.Substring(0,12))...)" })"
Say "- GPU: $($gpu.Name), driver $($gpu.DriverVersion); device $Device"
Say "- CPU: $cpu, RAM $ram GB, $os"
Say ''

# 5. GenAI run
$bench = @'
import json, sys, time
import openvino as ov, openvino_genai as og
gguf, device, n_new, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
core = ov.Core()
info = {"openvino": ov.get_version(), "genai": og.__version__ if hasattr(og, "__version__") else "?",
        "devices": {d: core.get_property(d, "FULL_DEVICE_NAME") for d in core.available_devices}}
t0 = time.time()
pipe = og.LLMPipeline(gguf, device, GGUF_READER="FRONTEND")  # the legacy GGUF reader cannot read these models
info["load_s"] = round(time.time() - t0, 1)
cfg = og.GenerationConfig(); cfg.max_new_tokens = n_new; cfg.do_sample = False
prompts = ["Write a Python function that parses an ISO 8601 date string and returns a datetime, with tests.",
           "Explain how a hash map handles collisions, with a short example.",
           "List the HTTP status codes a REST API should return for common errors, one line each.",
           "Plan a three-day trip to Kyoto for someone who likes food and temples."]
pipe.generate("Hello", og.GenerationConfig(max_new_tokens=8))  # warm-up, not recorded
rows = []
for p in prompts:
    r = pipe.generate([p], cfg)
    m = r.perf_metrics
    rows.append({"tokens": m.get_num_generated_tokens(), "ttft_ms": m.get_ttft().mean, "tpot_ms": m.get_tpot().mean,
                 "tok_s": m.get_throughput().mean, "text": r.texts[0][:200]})
info["rows"] = rows
json.dump(info, open(out, "w"), indent=1)
'@
Set-Content -Encoding utf8 "$Dir\bench.py" $bench
$json = "$Dir\results\genai-$stamp.json"
$ErrorActionPreference = 'Continue'
& $vpy "$Dir\bench.py" $gguf $Device $MaxNewTokens $json 2> "$Dir\results\genai-$stamp.err"
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -ne 0) { Say "GenAI run FAILED; see results\genai-$stamp.err"; $log | Set-Content -Encoding utf8 $report; exit 1 }
$res = Get-Content $json -Raw | ConvertFrom-Json
Say "- OpenVINO $($res.openvino), GenAI $($res.genai), model load $($res.load_s) s"
Say ''
Say '| prompt | tokens | TTFT (ms) | time per output token (ms) | tokens/s |'
Say '|---|---|---|---|---|'
$i = 0
foreach ($r in $res.rows) { $i++; Say ("| {0} | {1} | {2:N0} | {3:N1} | {4:N1} |" -f $i, $r.tokens, $r.ttft_ms, $r.tpot_ms, $r.tok_s) }
Say ''
$log | Set-Content -Encoding utf8 $report
Write-Host ''
Write-Host "Report written to $report. Paste its contents back to the Prism team."
