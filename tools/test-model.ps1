# tools/test-model.ps1
#
# Can a small local model drive the tmcommand bar from an Egyptian Arabic
# command? Runs 30 commands through qwen2.5-1.5b-instruct with a GBNF grammar
# built from the tmcommand 0.37 action schema, scores every answer against the
# JSON the command layer expects, and writes one report.
#
#   irm https://raw.githubusercontent.com/XxSweEfxX/sanad/main/tools/test-model.ps1 | iex
#
# Needs Windows and internet once (the llama.cpp build is about 24 MB). The
# model, qwen2.5-1.5b-instruct-q4_k_m.gguf, must be somewhere under the user
# profile. Everything the script writes lands in %USERPROFILE%\tmt.
# No admin, no prompts, nothing system-wide.

function Invoke-TMModelTest {

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
$NL = [char]10

# ---- helpers -------------------------------------------------------------

function FirstJson($text) {
  $start = $text.IndexOf('{')
  if ($start -lt 0) { return $null }
  $depth = 0
  for ($i = $start; $i -lt $text.Length; $i++) {
    if ($text[$i] -eq '{') { $depth++ }
    elseif ($text[$i] -eq '}') {
      $depth--
      if ($depth -eq 0) {
        $obj = $null
        try { $obj = $text.Substring($start, $i - $start + 1) | ConvertFrom-Json } catch { }
        return $obj
      }
    }
  }
  return $null
}

function Get-FailReason($expected, $got) {
  if (-not $got) { return 'no json in the answer' }
  if ([string]$got.verb -ne [string]$expected.verb) { return 'verb ' + $got.verb }
  $names = @()
  if ($got.args) { $names = $got.args.PSObject.Properties.Name }
  foreach ($prop in $expected.args.PSObject.Properties) {
    $key = $prop.Name
    $want = $prop.Value
    if ($names -notcontains $key) {
      # a missing argument that already equals the layer's default is fine
      if (($key -eq 'include_screenshot' -and -not $want) -or
          ($key -eq 'clickable_only' -and $want) -or
          ($key -eq 'visible_only' -and $want) -or
          ($key -eq 'duration')) { continue }
      return $key + ' missing'
    }
    $value = $got.args.$key
    if ($want -is [bool]) {
      if ([bool]$value -ne $want) { return $key + ' ' + $value }
    }
    elseif ($want -is [int] -or $want -is [long] -or $want -is [double]) {
      if ([math]::Abs([double]$value - [double]$want) -gt 0.05) { return $key + ' ' + $value }
    }
    elseif (([string]$value).Trim() -ne ([string]$want).Trim()) { return $key + ' ' + $value }
  }
  return ''
}

# ---- 1. the model --------------------------------------------------------

$work = Join-Path $env:USERPROFILE 'tmt'
New-Item -ItemType Directory -Force $work | Out-Null

$model = $null
$places = @(
  (Join-Path $env:USERPROFILE 'Downloads'),
  (Join-Path $env:USERPROFILE 'Desktop'),
  (Join-Path $env:USERPROFILE 'Documents'),
  $env:USERPROFILE,
  $work
)
foreach ($place in $places) {
  if (-not (Test-Path $place)) { continue }
  $hit = Get-ChildItem $place -Filter '*qwen2.5-1.5b-instruct*q4_k_m*.gguf' -File -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { $model = $hit.FullName; break }
}
if (-not $model) {
  $hit = Get-ChildItem $env:USERPROFILE -Filter '*qwen2.5-1.5b-instruct*q4_k_m*.gguf' -File -Recurse -Depth 4 -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { $model = $hit.FullName }
}
if (-not $model) {
  Write-Host 'MODEL NOT FOUND: put qwen2.5-1.5b-instruct-q4_k_m.gguf in Downloads and run again.'
  return
}
Write-Host ('model:     ' + $model)

# ---- 2. llama.cpp, newest windows cpu build ------------------------------

$asset = $null
try {
  $releases = Invoke-RestMethod 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10' -Headers @{ 'User-Agent' = 'tmcommand-test' }
}
catch {
  Write-Host ('cannot reach github: ' + $_.Exception.Message)
  return
}
foreach ($pattern in @('^llama-b\d+-bin-win-cpu-x64\.zip$', '^llama-b\d+-bin-win-(avx2|vulkan)-x64\.zip$')) {
  foreach ($release in $releases) {
    $found = $release.assets | Where-Object { $_.name -match $pattern } | Select-Object -First 1
    if ($found) { $asset = $found; break }
  }
  if ($asset) { break }
}
if (-not $asset) {
  Write-Host 'no llama.cpp windows build in the last 10 releases; open https://github.com/ggml-org/llama.cpp/releases'
  return
}
Write-Host ('llama.cpp: ' + $asset.name)

$zip = Join-Path $work 'llama.zip'
if (-not (Test-Path $zip)) { Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing }

$bin = Join-Path $work 'llama'
if (Test-Path $bin) { Remove-Item $bin -Recurse -Force }
Expand-Archive $zip $bin -Force

$server = (Get-ChildItem $bin -Recurse -Filter llama-server.exe | Select-Object -First 1).FullName
$sub = ''
if (-not $server) {
  $server = (Get-ChildItem $bin -Recurse -Filter llama.exe | Select-Object -First 1).FullName
  $sub = 'serve'
}
if (-not $server) {
  Write-Host 'llama.cpp did not extract as expected'
  return
}
Write-Host ('binary:    ' + $server + ' ' + $sub)

# ---- 3. the test set, base64 so the arabic cannot be mangled -------------

$B64 = @(
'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',
'c/Ci+eWbxn8BA9DfJ2IiAAA='
) -join ''

$stream = New-Object System.IO.MemoryStream(, [Convert]::FromBase64String($B64))
$gzip = New-Object System.IO.Compression.GzipStream($stream, [System.IO.Compression.CompressionMode]::Decompress)
$text = (New-Object System.IO.StreamReader($gzip, [System.Text.Encoding]::UTF8)).ReadToEnd()

$cut = $text.IndexOf('@@GRAMMAR@@')
$grammar = $text.Substring($cut + 11).Trim()
$lines = $text.Substring(0, $cut).TrimEnd() -split $NL
$system = $lines[0].Replace('\n', $NL)

$cases = @()
foreach ($line in $lines[1..($lines.Count - 1)]) {
  if (-not $line.Trim()) { continue }
  $field = $line -split '\|', 3
  $cases += [pscustomobject]@{
    id       = $field[0]
    arabic   = $field[1]
    expected = ($field[2] | ConvertFrom-Json)
  }
}
Write-Host ('cases:     ' + $cases.Count)

# ---- 4. run them ---------------------------------------------------------

$port = 8749
$arguments = @('-m', ('"' + $model + '"'), '-c', '2048', '--host', '127.0.0.1', '--port', "$port", '--no-warmup')
if ($sub) { $arguments = @($sub) + $arguments }

Write-Host 'starting llama-server...'
$proc = Start-Process -FilePath $server -ArgumentList $arguments -PassThru -WindowStyle Hidden
$up = $false
for ($i = 0; $i -lt 120; $i++) {
  try {
    $health = Invoke-RestMethod "http://127.0.0.1:$port/health" -TimeoutSec 2
    if ($health.status -eq 'ok') { $up = $true; break }
  }
  catch { }
  Start-Sleep -Milliseconds 500
}
if (-not $up) {
  Write-Host 'llama-server did not come up'
  Stop-Process $proc -Force -ErrorAction SilentlyContinue
  return
}

$results = @()
try {
  foreach ($case in $cases) {
    $prompt = '<|im_start|>system' + $NL + $system + '<|im_end|>' + $NL + '<|im_start|>user' + $NL + $case.arabic + '<|im_end|>' + $NL + '<|im_start|>assistant' + $NL
    $body = @{
      prompt       = $prompt
      n_predict    = 90
      temperature  = 0
      top_k        = 1
      seed         = 1
      cache_prompt = $false
      grammar      = $grammar
      stop         = @('<|im_end|>')
    } | ConvertTo-Json -Compress

    $answer = ''
    try {
      $answer = (Invoke-RestMethod "http://127.0.0.1:$port/completion" -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8' -TimeoutSec 300).content
    }
    catch { $answer = '' }

    $reason = Get-FailReason $case.expected (FirstJson $answer)
    $ok = ([string]$reason -eq '')
    $results += [pscustomobject]@{
      id       = $case.id
      arabic   = $case.arabic
      verb     = $case.expected.verb
      ok       = $ok
      reason   = $reason
      answer   = $answer.Trim()
    }
    $mark = 'fail'
    if ($ok) { $mark = 'ok' }
    Write-Host ('{0}/{1} {2} {3}' -f $results.Count, $cases.Count, $case.id, $mark)
  }
}
finally {
  Stop-Process $proc -Force -ErrorAction SilentlyContinue
}

# ---- 5. report -----------------------------------------------------------

$passed = ($results | Where-Object { $_.ok }).Count
$report = Join-Path $work 'tmtest-result.txt'

$out = @()
$out += 'tmcommand small model test'
$out += 'when:   ' + [string](Get-Date)
$out += 'model:  ' + $model
$out += 'score:  ' + $passed + ' / ' + $results.Count
$out += ''
foreach ($row in $results) {
  $mark = 'FAIL'
  if ($row.ok) { $mark = 'PASS' }
  $out += ('{0}  {1}  {2}  {3}' -f $row.id, $mark, $row.verb, $row.arabic)
  if (-not $row.ok) {
    $out += '      why: ' + $row.reason
    $out += '      got: ' + $row.answer
  }
}
$out | Set-Content $report -Encoding UTF8

# worst = it picked the wrong action, or answered with nothing usable,
# before one that only got an argument wrong
$worst = $results | Where-Object { -not $_.ok } | Sort-Object { if ($_.reason -like 'verb *' -or $_.reason -eq 'no json in the answer') { 0 } else { 1 } } | Select-Object -First 3

Write-Host ''
Write-Host ('score: ' + $passed + ' / ' + $results.Count)
Write-Host ('file:  ' + $report)
if ($worst) {
  Write-Host 'worst three:'
  foreach ($row in $worst) {
    Write-Host ('  ' + $row.id + '  ' + $row.arabic + '  ->  ' + $row.reason)
  }
}
else {
  Write-Host 'nothing failed.'
}
}

Invoke-TMModelTest
