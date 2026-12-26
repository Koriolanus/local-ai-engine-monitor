# strata-overlay.ps1 — universal compact always-on-top translucent local AI engine monitor.
# v2.2.0: explicit "Stop engines and exit" control for verified local adapters, plus -StopEngines.
# v2.1.1: adaptive wrapped details, fresh-only vLLM/SGLang rates, current Ollama runner telemetry.
# v2.1.0: discovers local engines via loopback API signatures and read-only process inspection,
# keeps the rich PolyStrata view and adds Ollama, llama.cpp, ComfyUI, LM Studio/OpenAI-compatible
# adapters plus a process-only fallback. Polling is read-only; only the explicit stop button/flag
# unloads models and terminates verified adapters that this monitor itself can control.
# Control: drag by header, wheel = opacity, – = collapse to strip, X / Esc = close,
# ‹ › = switch/pin engine, click the position chip = return to auto selection.
#
# Settings resolve in this order (later wins):
#   built-in defaults < overlay.config.json beside this script < environment < CLI parameters.
# The API key is never stored in the repo: it is read from apiKeyEnv, or from the PolyStrata
# server JSON at configPath as a last resort. A key is sent only to the configured baseUrl.
param(
  [string]$BaseUrl = "",
  [string]$ConfigPath = "",
  [int]$IntervalMs = 0,
  [switch]$Snapshot,
  [switch]$List,
  [switch]$NoDiscovery,
  [string]$Engine = "",
  [string[]]$ExtraEndpoint = @(),
  [string]$LmsPath = "",
  [switch]$StopEngines,
  [switch]$UiSelfTest
)
$ErrorActionPreference = "Stop"
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
$script:GB = 1GB

# ---- portable settings -------------------------------------------------------
$script:Settings = @{
  baseUrl             = "http://127.0.0.1:8080"
  configPath          = ""
  intervalMs          = 1000
  apiKeyEnv           = "POLYSTRATA_API_KEY"
  discovery           = $true
  discoveryIntervalMs = 5000
  lmsPath             = ""
  extraEndpoints      = @()
}
$script:SettingsFile = Join-Path $PSScriptRoot "overlay.config.json"
if (Test-Path -LiteralPath $script:SettingsFile) {
  try {
    $userCfg = Get-Content -LiteralPath $script:SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($key in @("baseUrl", "configPath", "intervalMs", "apiKeyEnv", "discovery", "discoveryIntervalMs", "lmsPath")) {
      $prop = $userCfg.PSObject.Properties[$key]
      if ($null -ne $prop -and $null -ne $prop.Value -and [string]$prop.Value -ne "") { $script:Settings[$key] = $prop.Value }
    }
    $ex = $userCfg.PSObject.Properties["extraEndpoints"]
    if ($null -ne $ex -and $null -ne $ex.Value) { $script:Settings.extraEndpoints = @($ex.Value | Where-Object { $_ -is [string] -and $_.Trim() }) }
  } catch {
    Write-Warning ("overlay.config.json ignored: " + $_.Exception.Message)
  }
}
if ($env:POLYSTRATA_CONFIG) { $script:Settings.configPath = $env:POLYSTRATA_CONFIG }
if ($BaseUrl) { $script:Settings.baseUrl = $BaseUrl }
if ($ConfigPath) { $script:Settings.configPath = $ConfigPath }
if ($IntervalMs -gt 0) { $script:Settings.intervalMs = $IntervalMs }
if ($NoDiscovery) { $script:Settings.discovery = $false }
if ($LmsPath) { $script:Settings.lmsPath = $LmsPath }
if ($env:LMSTUDIO_LMS_PATH) { $script:Settings.lmsPath = $env:LMSTUDIO_LMS_PATH }
$script:BaseUrl = ([string]$script:Settings.baseUrl).Trim().TrimEnd("/")
$script:IntervalMs = [Math]::Max(250, [int]$script:Settings.intervalMs)
$script:DiscoveryMs = [Math]::Max(1000, [int]$script:Settings.discoveryIntervalMs)
$script:DiscoveryEnabled = [bool]$script:Settings.discovery
$script:ApiKeyEnv = [string]$script:Settings.apiKeyEnv
$script:RequestedEngine = $Engine
$script:ExtraUrls = New-Object System.Collections.Generic.List[string]
foreach ($u in @($script:Settings.extraEndpoints)) { if ($u -and ([string]$u).Trim()) { $script:ExtraUrls.Add(([string]$u).Trim()) } }
if ($env:OVERLAY_EXTRA_ENDPOINTS) {
  foreach ($u in ($env:OVERLAY_EXTRA_ENDPOINTS -split ";")) { if ($u.Trim()) { $script:ExtraUrls.Add($u.Trim()) } }
}
foreach ($u in @($ExtraEndpoint)) { if ($u -and $u.Trim()) { $script:ExtraUrls.Add($u.Trim()) } }
$script:ConfigPath = ""
if ($script:Settings.configPath) {
  $cp = [Environment]::ExpandEnvironmentVariables([string]$script:Settings.configPath)
  if (-not [System.IO.Path]::IsPathRooted($cp)) { $cp = Join-Path $PSScriptRoot $cp }
  $script:ConfigPath = $cp
}
$script:ApiKey = ""
$script:LogPath = Join-Path $PSScriptRoot "overlay.log"
$script:SelfPath = Join-Path $PSScriptRoot "strata-overlay.ps1"
$script:LmsCliCandidate = [string]$script:Settings.lmsPath
$script:LmsCliResolved = ""
$script:LmsCliResolvedSet = $false
$script:KindPriority = @{ polystrata = 10; comfyui = 20; ollama = 30; llamacpp = 40; lmstudio = 45; openai = 50; process = 60 }
$script:RecentActiveWindowSec = 30.0

# ---- small helpers -----------------------------------------------------------
function Get-Field($obj, [string]$name) {
  if ($null -eq $obj) { return $null }
  try {
    $value = $null
    if ($obj -is [System.Collections.IDictionary]) {
      if (-not $obj.Contains($name)) { return $null }
      $value = $obj[$name]
    } else {
      $p = $obj.PSObject.Properties[$name]
      if ($null -eq $p) { return $null }
      $value = $p.Value
    }
    # PowerShell unrolls arrays on function output. Preserve lists so callers can
    # distinguish a valid empty array from a missing or malformed field.
    if ($value -is [System.Collections.IList] -and $value -isnot [string]) { return ,$value }
    return $value
  } catch { }
  return $null
}
function Get-List($v) {
  $out = New-Object System.Collections.ArrayList
  if ($null -ne $v) {
    if ($v -is [string] -or $v -is [System.Collections.IDictionary] -or $v -is [System.Management.Automation.PSCustomObject]) {
      [void]$out.Add($v)
    } else {
      foreach ($x in $v) { if ($null -ne $x) { [void]$out.Add($x) } }
    }
  }
  return @($out.ToArray())
}
function Get-NowSec {
  return ([DateTime]::UtcNow.Ticks / 10000000.0)
}
function Get-ApiKey {
  try {
    if ($script:ApiKeyEnv) {
      $envKey = [Environment]::GetEnvironmentVariable($script:ApiKeyEnv)
      if ($envKey) { return [string]$envKey }
    }
  } catch { }
  try {
    if ($script:ConfigPath -and (Test-Path -LiteralPath $script:ConfigPath)) {
      $cfg = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
      $v = Get-Field $cfg "api_key"
      if ($v) { return [string]$v }
    }
  } catch { }
  return ""
}
function Invoke-HttpResponse([string]$url, [int]$timeoutMs = 1200, [string]$apiKey = "") {
  $resp = $null
  $reader = $null
  $tcp = $null
  $result = @{ Ok = $false; RawOk = $false; Status = 0; Json = $null; Text = "" }
  try {
    $uri = [Uri]$url
    if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @("http", "https")) { return $result }
    # HttpWebRequest on Windows may wait its full timeout for a refused loopback
    # connection. A quick TCP gate keeps a dead configured engine from stalling UI.
    $tcp = New-Object System.Net.Sockets.TcpClient
    $iar = $tcp.BeginConnect($uri.Host, $uri.Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne(120)) { return $result }
    $tcp.EndConnect($iar)
    $tcp.Close(); $tcp = $null
    $req = [System.Net.HttpWebRequest]::Create($uri)
    $req.Method = "GET"
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    $req.Accept = "application/json"
    $req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
    $req.KeepAlive = $false
    $req.UserAgent = "EngineOverlay/2.2.0"
    if ($apiKey) { $req.Headers.Add("Authorization", "Bearer " + $apiKey) }
    $resp = $req.GetResponse()
    $result.Status = [int]$resp.StatusCode
    $stream = $resp.GetResponseStream()
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
    $txt = $reader.ReadToEnd()
    $result.Text = [string]$txt
    if ($txt -and $txt.Trim()) {
      $result.RawOk = $true
      try { $result.Json = ($txt | ConvertFrom-Json); $result.Ok = $true } catch { }
    }
    return $result
  } catch {
    $errResp = $null
    $ex = $_.Exception
    for ($depth = 0; $depth -lt 4 -and $null -ne $ex; $depth++) {
      if ($ex -is [System.Net.WebException]) { $errResp = $ex.Response; break }
      $ex = $ex.InnerException
    }
    if ($errResp) {
      try { $result.Status = [int]$errResp.StatusCode } catch { }
      try { $errResp.Close() } catch { }
    }
    return $result
  } finally {
    if ($tcp) { try { $tcp.Close() } catch { } }
    if ($reader) { try { $reader.Dispose() } catch { } }
    if ($resp) { try { $resp.Close() } catch { } }
  }
}
function Invoke-HttpJson([string]$url, [int]$timeoutMs = 1200, [string]$apiKey = "") {
  $r = Invoke-HttpResponse $url $timeoutMs $apiKey
  if ($r.Ok -and $null -ne $r.Json) { return $r.Json }
  return $null
}
function Invoke-HttpText([string]$url, [int]$timeoutMs = 900, [string]$apiKey = "") {
  $r = Invoke-HttpResponse $url $timeoutMs $apiKey
  if ($r.RawOk -and $r.Text) { return [string]$r.Text }
  return $null
}
function Invoke-HttpPostJson([string]$url, $payload, [int]$timeoutMs = 1200) {
  # Used only by the explicit stop action to ask a local engine to unload its models.
  $req = $null; $resp = $null; $body = $null; $reader = $null
  try {
    $req = [System.Net.HttpWebRequest]::Create([Uri]$url)
    $req.Method = "POST"
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    $req.ContentType = "application/json"
    $req.Accept = "application/json"
    $req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
    $req.KeepAlive = $false
    $req.UserAgent = "EngineOverlay/2.2.0"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Compress -Depth 6))
    $req.ContentLength = $bytes.Length
    $body = $req.GetRequestStream()
    $body.Write($bytes, 0, $bytes.Length)
    $body.Dispose(); $body = $null
    $resp = $req.GetResponse()
    $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    $txt = $reader.ReadToEnd()
    $result = @{ Ok = $true; Status = [int]$resp.StatusCode; Text = [string]$txt }
    try { $result.Json = ($txt | ConvertFrom-Json) } catch { }
    return $result
  } catch {
    return @{ Ok = $false; Status = 0; Text = ""; Json = $null }
  } finally {
    if ($body) { try { $body.Dispose() } catch { } }
    if ($reader) { try { $reader.Dispose() } catch { } }
    if ($resp) { try { $resp.Close() } catch { } }
  }
}
function ConvertFrom-PrometheusText([string]$text) {
  $metrics = @{}
  if (-not $text) { return $metrics }
  foreach ($rawLine in ($text -split "`r?`n")) {
    $line = $rawLine.Trim()
    if (-not $line -or $line.StartsWith("#")) { continue }
    $m = [regex]::Match($line, '^([a-zA-Z_:][a-zA-Z0-9_:]*)(?:\{.*\})?\s+(\S+)(?:\s+\S+)?$')
    if (-not $m.Success) { continue }
    $name = $m.Groups[1].Value
    $v = 0.0
    if (-not [double]::TryParse($m.Groups[2].Value, [System.Globalization.NumberStyles]::Float, $script:Inv, [ref]$v)) { continue }
    if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { continue }
    if (-not $metrics.ContainsKey($name)) { $metrics[$name] = @{ Sum = 0.0; Count = 0; Min = $v; Max = $v; Last = $v } }
    $a = $metrics[$name]
    $a.Sum += $v; $a.Count += 1; $a.Last = $v
    if ($v -lt [double]$a.Min) { $a.Min = $v }
    if ($v -gt [double]$a.Max) { $a.Max = $v }
  }
  return $metrics
}
function Get-PromSum($metrics, [string]$name) {
  if ($metrics.ContainsKey($name)) { return [double]$metrics[$name].Sum }
  return $null
}
function Get-PromMax($metrics, [string]$name) {
  if ($metrics.ContainsKey($name)) { return [double]$metrics[$name].Max }
  return $null
}
function FmtN($v, [string]$fmt = "0.0") {
  if ($null -eq $v) { return "—" }
  try { return ([double]$v).ToString($fmt, $script:Inv) } catch { return "—" }
}
function FmtI($v) {
  if ($null -eq $v) { return "—" }
  try { return ([double]$v).ToString("N0", $script:Inv).Replace(",", " ") } catch { return "—" }
}
function FmtRate($v) {
  if ($null -eq $v) { return "—" }
  try {
    $n = [double]$v
    if ($n -ge 100) { return $n.ToString("0", $script:Inv) }
    return $n.ToString("0.0", $script:Inv)
  } catch { return "—" }
}
function FmtCtx($v) {
  if ($null -eq $v) { return "—" }
  try {
    $n = [double]$v
    if ($n -ge 1000000) { return ($n / 1000000.0).ToString("0.##", $script:Inv) + "M" }
    if ($n -ge 1000) { return ($n / 1000.0).ToString("0.#", $script:Inv) + "k" }
    return [string]$n
  } catch { return "—" }
}
function FmtGiB($bytes) {
  if ($null -eq $bytes) { return "—" }
  try { return ([double]$bytes / $script:GB).ToString("0.0", $script:Inv) } catch { return "—" }
}
function FmtUptime($s) {
  if ($null -eq $s) { return "—" }
  try {
    $t = [int64][double]$s
    if ($t -ge 86400) { return ("{0}д {1}ч" -f [int]($t / 86400), [int](($t % 86400) / 3600)) }
    if ($t -ge 3600) { return ("{0}ч {1:00}м" -f [int]($t / 3600), [int](($t % 3600) / 60)) }
    if ($t -ge 60) { return ("{0}м {1:00}с" -f [int]($t / 60), [int]($t % 60)) }
    return "$t с"
  } catch { return "—" }
}
function Pick($a, $b) {
  if ($null -ne $a) { return $a }
  return $b
}
function Get-ShortModelName([string]$raw) {
  if (-not $raw) { return "" }
  $s = $raw.Trim().Trim('"')
  $s = $s.Replace("/", "\")
  $leaf = $s
  $idx = $s.LastIndexOf("\")
  if ($idx -ge 0 -and $idx -lt ($s.Length - 1)) { $leaf = $s.Substring($idx + 1) }
  if ($leaf -match '^sha256-[0-9a-fA-F]{16,}$') { return $leaf.Substring(0, 19) + "…" }
  $leaf = $leaf -replace '(?i)\.gguf$', ''
  return $leaf
}
function Get-UrlDisplay([string]$url) {
  try { $u = [Uri]$url; return ($u.Host + ":" + $u.Port) } catch { return $url }
}
function Get-UrlPort([string]$url) {
  try { $u = [Uri]$url; if ($u.Port -gt 0) { return $u.Port } } catch { }
  return 0
}
function Get-ExpiryLabel($expiresAt) {
  if ($null -eq $expiresAt) { return "" }
  try {
    $dto = [DateTimeOffset]::Parse([string]$expiresAt, $script:Inv, [System.Globalization.DateTimeStyles]::AssumeUniversal)
    $local = $dto.ToLocalTime()
    $now = [DateTimeOffset]::Now
    if ($local.Date -eq $now.Date) { return "до " + $local.ToString("HH:mm", $script:Inv) }
    return "до " + $local.ToString("dd.MM HH:mm", $script:Inv)
  } catch { return "" }
}
function Get-KindOrder([string]$kind) {
  if ($script:KindPriority.ContainsKey($kind)) { return [int]$script:KindPriority[$kind] }
  return 99
}
function Get-EngineSortKey($snapOrDesc) {
  $kind = [string]$snapOrDesc.Kind
  $port = 0
  if ($null -ne $snapOrDesc.Port) { try { $port = [int]$snapOrDesc.Port } catch { $port = 0 } }
  $tail = [string]$snapOrDesc.Id
  if ($snapOrDesc.Pid) { $tail = ([int]$snapOrDesc.Pid).ToString("000000") }
  return ("{0:000}|{1:00000}|{2}" -f (Get-KindOrder $kind), $port, $tail)
}
function Enter-SingleInstance([string]$name) {
  $createdNew = $false
  $m = $null
  try { $m = New-Object System.Threading.Mutex($true, $name, [ref]$createdNew) } catch { return $null }
  if (-not $createdNew) { try { $m.Dispose() } catch { }; return $null }
  return $m
}
function Resolve-LmsCliPath {
  if ($script:LmsCliResolvedSet) { return $script:LmsCliResolved }
  $script:LmsCliResolvedSet = $true
  $candidates = @()
  if ($script:LmsCliCandidate) { $candidates += $script:LmsCliCandidate }
  try { $cmd = Get-Command "lms.exe" -ErrorAction SilentlyContinue; if ($cmd -and $cmd.Source) { $candidates += $cmd.Source } } catch { }
  $homeDir = [Environment]::GetFolderPath("UserProfile")
  if ($homeDir) { $candidates += (Join-Path $homeDir ".lmstudio\bin\lms.exe") }
  if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA "lm-studio\bin\lms.exe") }
  $found = ""
  foreach ($c in $candidates) {
    if (-not $c) { continue }
    try {
      $expanded = [Environment]::ExpandEnvironmentVariables([string]$c)
      if (Test-Path -LiteralPath $expanded -PathType Leaf) { $found = (Resolve-Path -LiteralPath $expanded).Path; break }
    } catch { }
  }
  $script:LmsCliResolved = $found
  return $found
}
function Invoke-CliJson([string]$exe, [string]$arguments, [int]$timeoutMs = 2500) {
  $proc = $null
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = $arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = Split-Path -Parent $exe
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    if (-not $proc.Start()) { return $null }
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit($timeoutMs)) {
      try { $proc.Kill() } catch { }
      return $null
    }
    $txt = $outTask.Result
    $null = $errTask.Result
    if ($proc.ExitCode -ne 0 -or -not $txt -or -not $txt.Trim()) { return $null }
    try { return ($txt | ConvertFrom-Json) } catch { return $null }
  } catch {
    return $null
  } finally {
    if ($proc) { try { $proc.Dispose() } catch { } }
  }
}

# ---- read-only Windows discovery helpers ------------------------------------
$script:KnownPortHints = @{
  11434 = "ollama"; 8188 = "comfyui"; 8189 = "comfyui"; 1234 = "lmstudio";
  8080 = "polystrata"; 8000 = "openai"; 8001 = "openai"; 30000 = "openai";
  5001 = "openai"; 5000 = "openai"; 7860 = "openai"; 1337 = "openai"; 8081 = "openai"
}
function ConvertFrom-NetstatLines($lines) {
  $found = @()
  foreach ($line in @($lines)) {
    $m = [regex]::Match([string]$line, '^\s*TCP\s+(\S+):(\d+)\s+\S+\s+LISTENING\s+(\d+)\s*$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $m.Success) { continue }
    $addr = $m.Groups[1].Value
    if ($addr -notin @("127.0.0.1", "0.0.0.0", "[::]", "[::1]", "::", "::1", "[::ffff:127.0.0.1]", "::ffff:127.0.0.1")) { continue }
    $pidValue = [int]$m.Groups[3].Value
    if ($pidValue -le 0) { continue }
    $urlHost = "127.0.0.1"
    if ($addr -eq "[::1]" -or $addr -eq "::1") { $urlHost = "[::1]" }
    $found += [pscustomobject]@{ Address = $addr; Port = [int]$m.Groups[2].Value; Pid = $pidValue; UrlHost = $urlHost }
  }
  return @($found)
}
function Get-TcpListeners {
  $lines = @()
  try {
    $netstat = Join-Path $env:SystemRoot "System32\netstat.exe"
    if (Test-Path -LiteralPath $netstat) { $lines = @(& $netstat -ano -p tcp 2>$null) }
  } catch { $lines = @() }
  if ($lines.Count -gt 0) { return @(ConvertFrom-NetstatLines $lines) }
  # Fallback for unusual systems where netstat is unavailable: slower but native.
  $out = @()
  try {
    foreach ($c in @(Get-NetTCPConnection -State Listen -ErrorAction Stop)) {
      $addr = [string]$c.LocalAddress
      if ($addr -notin @("127.0.0.1", "0.0.0.0", "::", "::1")) { continue }
      $hostPart = "127.0.0.1"; if ($addr -eq "::1") { $hostPart = "[::1]" }
      $out += [pscustomobject]@{ Address = $addr; Port = [int]$c.LocalPort; Pid = [int]$c.OwningProcess; UrlHost = $hostPart }
    }
  } catch { }
  return @($out)
}
function Get-ProcessClassification($p) {
  if ($null -eq $p) { return $null }
  $name = ([System.IO.Path]::GetFileNameWithoutExtension([string]$p.Name)).ToLowerInvariant()
  $cmd = [string]$p.CommandLine
  $low = $cmd.ToLowerInvariant().Replace("/", "\")
  if ($name -eq "ollama") {
    if ($low -match '(?i)(^|\s)serve(\s|$)') { return @{ Hint = "ollama"; Label = "Ollama"; ProcessOnly = $false } }
    return @{ Hint = "ollama-cli"; Label = "Ollama CLI"; ProcessOnly = $true }
  }
  if ($name -eq "ollama app") { return @{ Hint = "ollama-app"; Label = "Ollama"; ProcessOnly = $true } }
  if ($name -eq "llama-server" -or $name -eq "llama_server") { return @{ Hint = "llamacpp"; Label = "llama.cpp"; ProcessOnly = $false } }
  if ($name -match '^llama-(cli|run|bench|perplexity|completion)$') { return @{ Hint = "llamacpp-cli"; Label = "llama.cpp CLI"; ProcessOnly = $true } }
  if ($name -eq "strata-poly") { return @{ Hint = "strata-engine"; Label = "PolyStrata engine"; ProcessOnly = $true } }
  if ($name -match '^koboldcpp') { return @{ Hint = "openai"; Label = "KoboldCpp"; ProcessOnly = $false } }
  if ($name -in @("lm studio", "lmstudio", "lms", "lms-server", "llmster")) { return @{ Hint = "lmstudio"; Label = "LM Studio"; ProcessOnly = $false } }
  if ($name -in @("jan", "jan-cli")) { return @{ Hint = "openai"; Label = "Jan"; ProcessOnly = $false } }
  if ($name -eq "gpt4all") { return @{ Hint = "openai"; Label = "GPT4All"; ProcessOnly = $false } }
  if ($name -match '^llamafile') { return @{ Hint = "openai"; Label = "llamafile"; ProcessOnly = $false } }
  if ($name -match '^vllm') { return @{ Hint = "openai"; Label = "vLLM"; ProcessOnly = $false } }
  if ($name -match '^sglang') { return @{ Hint = "openai"; Label = "SGLang"; ProcessOnly = $false } }
  if ($name -match '^text-generation-launcher') { return @{ Hint = "openai"; Label = "Text Generation WebUI"; ProcessOnly = $false } }
  if ($name -match '^tabbyapi') { return @{ Hint = "openai"; Label = "TabbyAPI"; ProcessOnly = $false } }
  if ($name -match '^local-ai') { return @{ Hint = "openai"; Label = "LocalAI"; ProcessOnly = $false } }
  if ($name -match '^mlx_lm') { return @{ Hint = "openai"; Label = "MLX-LM"; ProcessOnly = $false } }
  if ($name -match '^mistralrs') { return @{ Hint = "openai"; Label = "mistral.rs"; ProcessOnly = $false } }
  if ($name -match '^tensorrt_llm') { return @{ Hint = "openai"; Label = "TensorRT-LLM"; ProcessOnly = $false } }
  if ($name -match '^comfyui') { return @{ Hint = "comfyui"; Label = "ComfyUI"; ProcessOnly = $false } }
  if ($name -match '^(python|pythonw|python3|py|node|bun|deno)$') {
    if ($low -match 'comfyui[^ \r\n]*\\main\.py|\\comfyui\\main\.py|\scomfyui\\main\.py') { return @{ Hint = "comfyui"; Label = "ComfyUI"; ProcessOnly = $false } }
    if ($low -match 'polystrata' -and $low -match '(server\.py|serve\\server)') { return @{ Hint = "polystrata"; Label = "PolyStrata"; ProcessOnly = $false } }
    if ($low -match '(^|\s|\\)vllm(\.|\s|\\|$)') { return @{ Hint = "openai"; Label = "vLLM"; ProcessOnly = $false } }
    if ($low -match '(^|\s|\\)sglang(\.|\s|\\|$)') { return @{ Hint = "openai"; Label = "SGLang"; ProcessOnly = $false } }
    if ($low -match 'text-generation-launcher|text-generation-webui|oobabooga') { return @{ Hint = "openai"; Label = "Text Generation WebUI"; ProcessOnly = $false } }
    if ($low -match 'koboldcpp') { return @{ Hint = "openai"; Label = "KoboldCpp"; ProcessOnly = $false } }
    if ($low -match 'tabbyapi') { return @{ Hint = "openai"; Label = "TabbyAPI"; ProcessOnly = $false } }
    if ($low -match 'lm.?studio|\blms-server\b') { return @{ Hint = "lmstudio"; Label = "LM Studio"; ProcessOnly = $false } }
  }
  return $null
}
function Get-TrackedProcesses {
  $names = @("ollama.exe", "ollama app.exe", "llama-server.exe", "llama-cli.exe", "llama-run.exe", "llama-bench.exe", "strata-poly.exe", "koboldcpp.exe", "lms.exe", "lms-server.exe", "llmster.exe", "LM Studio.exe", "lmstudio.exe", "jan.exe", "gpt4all.exe", "llamafile.exe", "vllm.exe", "sglang.exe", "text-generation-launcher.exe", "tabbyapi.exe", "local-ai.exe", "mlx_lm.exe", "mistralrs.exe", "tensorrt_llm.exe", "comfyui.exe", "python.exe", "pythonw.exe", "python3.exe", "node.exe", "bun.exe", "deno.exe")
  $filter = (($names | ForEach-Object { "Name='" + $_ + "'" }) -join " OR ")
  try {
    $ps = @(Get-CimInstance Win32_Process -Filter $filter -ErrorAction Stop)
    return @($ps)
  } catch { return @() }
}
function Get-EngineCandidates {
  $list = @{}
  $procs = @()
  $listeners = @()
  if ($script:DiscoveryEnabled) {
    $procs = @(Get-TrackedProcesses)
    $listeners = @(Get-TcpListeners)
  }
  $procById = @{}
  foreach ($p in $procs) { $procById[[int]$p.ProcessId] = $p }
  # Keep one URL per port, preferring an IPv4 loopback listener.
  $byPort = @{}
  foreach ($l in ($listeners | Sort-Object Port, @{Expression = { if ($_.UrlHost -eq "127.0.0.1") { 0 } else { 1 } } })) {
    if (-not $byPort.ContainsKey([int]$l.Port)) { $byPort[[int]$l.Port] = $l }
  }
  foreach ($l in $byPort.Values) {
    $proc = $null
    if ($procById.ContainsKey([int]$l.Pid)) { $proc = $procById[[int]$l.Pid] }
    $cls = $null
    if ($proc) { $cls = Get-ProcessClassification $proc }
    $hint = ""
    if ($script:KnownPortHints.ContainsKey([int]$l.Port)) { $hint = [string]$script:KnownPortHints[[int]$l.Port] }
    if ($cls) { $hint = [string]$cls.Hint }
    if (-not $hint -and -not $cls) { continue }
    if ($cls -and $cls.ProcessOnly) { continue }
    $url = "http://" + $l.UrlHost + ":" + $l.Port
    $cand = @{
      Id = "probe|" + $url; Url = $url; Port = [int]$l.Port; Pid = [int]$l.Pid; Hint = $hint; Proc = $proc; ProcLabel = ""
      Configured = $false; ForceConfigured = $false; ProcessOnly = $false
    }
    if ($cls) { $cand.ProcLabel = [string]$cls.Label }
    $list[$cand.Id] = $cand
  }
  # Configured PolyStrata endpoint is always monitored (with auth only there).
  $cfgUrl = $script:BaseUrl
  $existing = $null
  foreach ($c in $list.Values) { if ($c.Url -eq $cfgUrl) { $existing = $c; break } }
  if ($existing) {
    $existing.Configured = $true; $existing.ForceConfigured = $true; $existing.Hint = "polystrata"; $existing.ProcLabel = "PolyStrata"
  } else {
    $cfgProc = $null
    if ($existing) { $cfgProc = $existing.Proc }
    $cfgCand = @{
      Id = "probe|" + $cfgUrl; Url = $cfgUrl; Port = (Get-UrlPort $cfgUrl); Pid = 0; Hint = "polystrata"; Proc = $null; ProcLabel = "PolyStrata"
      Configured = $true; ForceConfigured = $true; ProcessOnly = $false
    }
    $list[$cfgCand.Id] = $cfgCand
  }
  # User-supplied extra endpoints (manual reserve for unusual ports/adapters).
  foreach ($raw in $script:ExtraUrls) {
    $u = $raw.Trim().TrimEnd("/")
    if ($u -notmatch '^https?://') { continue }
    $already = $false
    foreach ($c in $list.Values) { if ($c.Url -eq $u) { $already = $true; break } }
    if (-not $already) {
      $cand = @{ Id = "probe|" + $u; Url = $u; Port = (Get-UrlPort $u); Pid = 0; Hint = "auto"; Proc = $null; ProcLabel = ""; Configured = $false; ForceConfigured = $false; ProcessOnly = $false }
      $list[$cand.Id] = $cand
    }
  }
  # Ollama runs one private llama-server child per resident model. Attach those
  # child endpoints to the daemon for optional live rates, and do not list the
  # private runners as separate visible engines.
  foreach ($oc in @($list.Values | Where-Object { $_.Hint -eq "ollama" -and $_.Pid -gt 0 })) {
    $oc.ChildUrls = @()
    $removeIds = @()
    foreach ($lc in @($list.Values)) {
      if ($lc.Id -eq $oc.Id -or $lc.Pid -le 0) { continue }
      $cur = [int]$lc.Pid
      $isChild = $false
      for ($depth = 0; $depth -lt 8; $depth++) {
        $curProc = $procById[$cur]
        if (-not $curProc) { break }
        $parent = [int]$curProc.ParentProcessId
        if ($parent -le 0) { break }
        if ($parent -eq [int]$oc.Pid) { $isChild = $true; break }
        $cur = $parent
      }
      if (-not $isChild) { continue }
      $childCls = $null
      if ($lc.Proc) { $childCls = Get-ProcessClassification $lc.Proc }
      if ($childCls -and $childCls.Hint -eq "llamacpp" -and $lc.Url) {
        if ($oc.ChildUrls -notcontains $lc.Url) { $oc.ChildUrls += [string]$lc.Url }
        $removeIds += $lc.Id
      }
    }
    foreach ($rid in $removeIds) { $list.Remove($rid) }
  }
  # Process-only fallback for classified engines not represented by any API candidate in their tree.
  $representedPids = @{}
  foreach ($c in $list.Values) { if ($c.Pid -gt 0) { $representedPids[[int]$c.Pid] = $true } }
  foreach ($p in $procs) {
    $pidValue = [int]$p.ProcessId
    if ($representedPids.ContainsKey($pidValue)) { continue }
    $cls = Get-ProcessClassification $p
    if (-not $cls) { continue }
    $related = $false
    $cur = $pidValue
    for ($depth = 0; $depth -lt 10; $depth++) {
      $curProc = $procById[$cur]
      if (-not $curProc) { break }
      $parent = [int]$curProc.ParentProcessId
      if ($parent -le 0) { break }
      if ($representedPids.ContainsKey($parent)) { $related = $true; break }
      $cur = $parent
    }
    if (-not $related) {
      foreach ($rpid in $representedPids.Keys) {
        $cur = [int]$rpid
        for ($depth = 0; $depth -lt 10; $depth++) {
          $curProc = $procById[$cur]
          if (-not $curProc) { break }
          $parent = [int]$curProc.ParentProcessId
          if ($parent -le 0) { break }
          if ($parent -eq $pidValue) { $related = $true; break }
          $cur = $parent
        }
        if ($related) { break }
      }
    }
    if ($related) { continue }
    $url = ""
    $ports = @($listeners | Where-Object { [int]$_.Pid -eq $pidValue } | Select-Object -ExpandProperty Port -Unique)
    $port = 0
    if ($ports.Count -gt 0) {
      $port = [int]$ports[0]
      $addr = @($listeners | Where-Object { [int]$_.Pid -eq $pidValue })[0].UrlHost
      $url = "http://" + $addr + ":" + $port
    }
    $id = "proc|" + $pidValue
    $list[$id] = @{
      Id = $id; Url = $url; Port = $port; Pid = $pidValue; Hint = [string]$cls.Hint; Proc = $p; ProcLabel = [string]$cls.Label
      Configured = $false; ForceConfigured = $false; ProcessOnly = $true
    }
  }
  return @($list.Values)
}

# ---- API fingerprints for auto-discovery ------------------------------------
function Test-PolyShape($obj) {
  if ($null -eq $obj) { return $false }
  return ($null -ne (Get-Field $obj "model") -or $null -ne (Get-Field $obj "loaded") -or $null -ne (Get-Field $obj "engine") -or $null -ne (Get-Field $obj "live"))
}
function Get-PolyVerification([string]$url, [string]$key = "", [int]$timeoutMs = 500) {
  $challenge = $false
  # Never send the key to a service that answers as a normal non-PolyStrata API.
  # A 401/403 is the only case where a single authenticated verification probe is allowed.
  foreach ($path in @("/v1/status", "/metrics")) {
    $r = Invoke-HttpResponse ($url + $path) $timeoutMs
    if ($r.Ok -and (Test-PolyShape $r.Json)) { return @{ Verified = $true; Reason = "public" } }
    if ($r.Status -eq 401 -or $r.Status -eq 403) { $challenge = $true }
  }
  if ($challenge -and $key) {
    foreach ($path in @("/v1/status", "/metrics")) {
      $r = Invoke-HttpResponse ($url + $path) $timeoutMs $key
      if ($r.Ok -and (Test-PolyShape $r.Json)) { return @{ Verified = $true; Reason = "authenticated" } }
    }
  }
  return @{ Verified = $false; Reason = $(if ($challenge) { "auth-required" } else { "not-polystrata" }) }
}
function Test-PolyApi([string]$url, [string]$key = "", [int]$timeoutMs = 500) {
  $v = Get-PolyVerification $url $key $timeoutMs
  return [bool]$v.Verified
}
function Test-LmStudioV1Shape($v1) {
  $models = Get-Field $v1 "models"
  if ($null -eq $models) { return $false }
  if ($models -isnot [System.Collections.IList]) { return $false }
  $arr = @(Get-List $models)
  if ($arr.Count -eq 0) { return $true }
  $first = $arr[0]
  return ($null -ne (Get-Field $first "loaded_instances") -or $null -ne (Get-Field $first "display_name") -or $null -ne (Get-Field $first "key"))
}
function Test-OllamaApi([string]$url, [int]$timeoutMs = 650) {
  $v = Invoke-HttpJson ($url + "/api/version") $timeoutMs
  return ($null -ne (Get-Field $v "version"))
}
function Test-ComfyApi([string]$url, [int]$timeoutMs = 800) {
  $s = Invoke-HttpJson ($url + "/system_stats") $timeoutMs
  $sys = Get-Field $s "system"
  return ($null -ne (Get-Field $sys "comfyui_version"))
}
function Test-LlamaApi([string]$url, [int]$timeoutMs = 650) {
  $p = Invoke-HttpJson ($url + "/props") $timeoutMs
  if ($null -eq $p) { return $false }
  return ($null -ne (Get-Field $p "default_generation_settings") -or $null -ne (Get-Field $p "model_path") -or $null -ne (Get-Field $p "total_slots"))
}
function Test-LmStudioApi([string]$url, [int]$timeoutMs = 650) {
  $v1 = Invoke-HttpJson ($url + "/api/v1/models") $timeoutMs
  if (Test-LmStudioV1Shape $v1) { return $true }
  $r = Invoke-HttpJson ($url + "/api/v0/models") $timeoutMs
  if ($null -eq $r) { return $false }
  $data = Get-Field $r "data"
  if ($null -eq $data) { return $false }
  $arr = @(Get-List $data)
  if ($arr.Count -eq 0) { return $true }
  $first = $arr[0]
  return ($null -ne (Get-Field $first "state") -or $null -ne (Get-Field $first "max_context_length") -or $null -ne (Get-Field $first "publisher"))
}
function Test-OpenAiApi([string]$url, [int]$timeoutMs = 650) {
  $r = Invoke-HttpJson ($url + "/v1/models") $timeoutMs
  if ($null -eq $r) { return $false }
  $data = Get-Field $r "data"
  if ($null -eq $data) { return $false }
  return ($data -is [System.Collections.IList])
}
function Get-OpenAiFlavor([string]$url, [int]$timeoutMs = 650) {
  $owners = @()
  $r = Invoke-HttpJson ($url + "/v1/models") $timeoutMs
  if ($null -ne $r) {
    foreach ($m in @(Get-List (Get-Field $r "data"))) {
      if ($null -ne $m) { $owners += ([string](Get-Field $m "owned_by")).ToLowerInvariant() }
    }
  }
  $metricsText = Invoke-HttpText ($url + "/metrics") $timeoutMs
  if ($metricsText) {
    if ($metricsText -match '(?m)^(?:#\s+(?:HELP|TYPE)\s+)?vllm:' -and $owners -contains "vllm") { return "vllm" }
    if ($metricsText -match '(?m)^(?:#\s+(?:HELP|TYPE)\s+)?sglang:' -and $owners -contains "sglang") { return "sglang" }
  }
  $info = Invoke-HttpJson ($url + "/server_info") $timeoutMs
  if ($null -eq $info) { $info = Invoke-HttpJson ($url + "/get_server_info") $timeoutMs }
  if ($null -ne $info -and $owners -contains "sglang" -and ($null -ne (Get-Field $info "model_path") -or $null -ne (Get-Field $info "model") -or $null -ne (Get-Field $info "context_length") -or $null -ne (Get-Field $info "context-length"))) { return "sglang" }
  return ""
}
function Set-OpenAiFlavorLabel($cand, [string]$flavor) {
  if ($flavor -eq "vllm") { $cand.ProcLabel = "vLLM" }
  elseif ($flavor -eq "sglang") { $cand.ProcLabel = "SGLang" }
}
function Get-CandidateKind($cand) {
  $url = [string]$cand.Url
  if (-not $url) { return "process" }
  $hint = [string]$cand.Hint
  $key = ""
  if ($cand.Configured) { $key = Get-ApiKey }
  if ($cand.ForceConfigured) {
    $ver = Get-PolyVerification $url $key
    $cand.Verified = [bool]$ver.Verified
    return "polystrata"   # unverified stays as an offline placeholder and never receives the key
  }
  if ($hint -eq "polystrata") {
    if (Test-PolyApi $url) { $cand.Verified = $true; return "polystrata" }
  } elseif ($hint -eq "ollama") {
    if (Test-OllamaApi $url) { return "ollama" }
  } elseif ($hint -eq "comfyui") {
    if (Test-ComfyApi $url) { return "comfyui" }
  } elseif ($hint -eq "llamacpp") {
    if (Test-LlamaApi $url) { return "llamacpp" }
  } elseif ($hint -eq "lmstudio") {
    if (Test-LmStudioApi $url) { return "lmstudio" }
    if (Test-LlamaApi $url) { return "llamacpp" }
    if (Test-OpenAiApi $url) { Set-OpenAiFlavorLabel $cand (Get-OpenAiFlavor $url); return "openai" }
  } elseif ($hint -eq "openai") {
    if (Test-LlamaApi $url) { return "llamacpp" }
    if (Test-LmStudioApi $url) { return "lmstudio" }
    if (Test-OpenAiApi $url) { Set-OpenAiFlavorLabel $cand (Get-OpenAiFlavor $url); return "openai" }
  }
  if ($hint -ne "auto" -and $hint -ne "polystrata" -and $hint -ne "ollama" -and $hint -ne "comfyui" -and $hint -ne "llamacpp" -and $hint -ne "lmstudio" -and $hint -ne "openai") {
    return $null
  }
  # Hint failed or auto: fingerprint well-known APIs in a deterministic order.
  if ($hint -ne "ollama" -and (Test-OllamaApi $url)) { return "ollama" }
  if ($hint -ne "comfyui" -and (Test-ComfyApi $url)) { return "comfyui" }
  if ($hint -ne "polystrata" -and (Test-PolyApi $url)) { $cand.Verified = $true; return "polystrata" }
  if ($hint -ne "llamacpp" -and (Test-LlamaApi $url)) { return "llamacpp" }
  if (Test-LmStudioApi $url) { return "lmstudio" }
  if (Test-OpenAiApi $url) { Set-OpenAiFlavorLabel $cand (Get-OpenAiFlavor $url); return "openai" }
  return $null
}
function Get-EngineLabel([string]$kind, $cand) {
  if ($kind -eq "process") { if ($cand.ProcLabel) { return [string]$cand.ProcLabel }; if ($cand.Proc) { return [string]$cand.Proc.Name }; return "процесс" }
  if ($kind -eq "polystrata") { return "PolyStrata" }
  if ($kind -eq "comfyui") { return "ComfyUI" }
  if ($kind -eq "ollama") { return "Ollama" }
  if ($kind -eq "llamacpp") { return "llama.cpp" }
  if ($kind -eq "lmstudio") { return "LM Studio" }
  if ($cand -and $cand.ProcLabel) { return [string]$cand.ProcLabel }
  return "OpenAI API"
}
function Find-EngineDescriptors([int]$timeoutMs = 700) {
  $candidates = @(Get-EngineCandidates)
  $out = @()
  foreach ($cand in ($candidates | Sort-Object @{Expression = { if ($_.Configured) { 0 } else { 1 } } }, @{Expression = { if ($_.ProcessOnly) { 1 } else { 0 } } }, Url)) {
    if ($cand.ProcessOnly -or -not $cand.Url) {
      if (-not $cand.Proc) { continue }
      $out += New-ProcessDescriptor $cand
      continue
    }
    $kind = Get-CandidateKind $cand
    if (-not $kind) {
      if ($cand.Proc) { $out += New-ProcessDescriptor $cand }
      continue
    }
    $name = Get-EngineLabel $kind $cand
    $id = $kind + "|" + $cand.Url
    $childUrls = @()
    if ($cand.ContainsKey("ChildUrls") -and $null -ne $cand.ChildUrls) { $childUrls = @($cand.ChildUrls) }
    $out += @{
      Id = $id; Kind = $kind; Name = $name; Url = $cand.Url; Port = [int]$cand.Port; Pid = [int]$cand.Pid; Proc = $cand.Proc
      Configured = [bool]$cand.Configured; Verified = [bool]($cand.ContainsKey("Verified") -and $cand.Verified); EndpointDisplay = (Get-UrlDisplay $cand.Url); ChildUrls = $childUrls
    }
  }
  # A recognized engine may own private helper processes (for example LM Studio's
  # authenticated llama-server child). Keep such runners inside their parent
  # component instead of displaying a second, opaque engine for the same model.
  $servicePids = @{}
  foreach ($d in $out) { if ($d.Kind -ne "process" -and [int]$d.Pid -gt 0) { $servicePids[[int]$d.Pid] = $true } }
  if ($servicePids.Count -gt 0) {
    $parents = @{}
    foreach ($pr in @(Get-TrackedProcesses)) { $parents[[int]$pr.ProcessId] = [int]$pr.ParentProcessId }
    $kept = @()
    foreach ($d in $out) {
      if ($d.Kind -eq "process") {
        $cur = [int]$d.Pid; $ownedChild = $false
        for ($depth = 0; $depth -lt 8; $depth++) {
          if (-not $parents.ContainsKey($cur)) { break }
          $parentPid = [int]$parents[$cur]
          if ($parentPid -le 0) { break }
          if ($servicePids.ContainsKey($parentPid)) { $ownedChild = $true; break }
          $cur = $parentPid
        }
        if ($ownedChild) { continue }
      }
      $kept += $d
    }
    $out = $kept
  }
  return @($out | Sort-Object { Get-EngineSortKey $_ }, Id)
}
function New-ProcessDescriptor($cand) {
  $p = $cand.Proc
  $pidValue = [int]$cand.Pid
  $name = [string]$cand.ProcLabel
  if (-not $name) { $name = [string]$p.Name }
  return @{
    Id = "process|" + $pidValue; Kind = "process"; Name = $name; Url = [string]$cand.Url; Port = [int]$cand.Port; Pid = $pidValue
    Proc = $p; Configured = $false; EndpointDisplay = (Get-UrlDisplay ([string]$cand.Url)); LabelHint = $cand.Hint
  }
}


# ---- common snapshot shape and telemetry adapters ----------------------------
function New-BaseSnap($desc) {
  return @{
    Id = [string]$desc.Id; Kind = [string]$desc.Kind; Name = [string]$desc.Name; Url = [string]$desc.Url; Port = [int]$desc.Port
    Pid = [int]$desc.Pid; EndpointDisplay = [string]$desc.EndpointDisplay; Online = $false; Active = $false; Loaded = $false
    Busy = 0.0; SupportsTps = $false; State = ""; Model = ""; Version = ""; Ctx = $null; Hist = $null
    MainTps = $null; Live = $false; MeanTps = $null; LastTps = $null
  }
}
function Get-PolySnapshot($desc) {
  $s = New-BaseSnap $desc
  $base = [string]$desc.Url
  $key = ""
  if ($desc.Configured) {
    if (-not $desc.Verified) { return $s }
    if (-not $script:ApiKey) { $script:ApiKey = Get-ApiKey }
    $key = [string]$script:ApiKey
  }
  $metrics = Invoke-HttpJson ($base + "/metrics") 1500 $key
  $status = Invoke-HttpJson ($base + "/v1/status") 1500 $key
  if ($null -eq $metrics -and $null -eq $status) {
    if ($desc.Configured -and $desc.ContainsKey("Verified")) { $desc.Verified = $false }
    return $s
  }
  $s.Online = $true
  $eng = Get-Field $metrics "engine"; $live = Get-Field $metrics "live"; $hw = Get-Field $metrics "hardware"
  $tot = Get-Field $metrics "totals"; $hist = Get-Field $metrics "history"; $reqs = @(Get-List (Get-Field $metrics "requests"))
  $stLast = Get-Field $status "last_timings"; $stAct = Get-Field $status "activity"
  $stMach = Get-Field $status "machine"; $stGpu = Get-Field $stMach "gpu"; $stRam = Get-Field $stMach "ram"
  $last = $null
  if ($reqs.Count -gt 0 -and $null -ne $reqs[0]) { $last = $reqs[0] }

  $s.Model = [string](Pick (Get-Field $eng "model") (Get-Field $status "model"))
  $s.Version = [string](Pick (Pick (Get-Field $eng "version") (Get-Field $eng "engine")) (Get-Field $status "engine"))
  $s.Ctx = Pick (Get-Field $eng "context") (Get-Field $eng "max_context")
  if ($null -eq $s.Ctx) { $s.Ctx = Get-Field $status "cache_max_tokens" }
  $s.LoadedFlag = Get-Field $status "loaded"
  $s.Uptime = Get-Field $status "uptime_s"

  $state = [string](Get-Field $live "state")
  if (-not $state) {
    if ($s.LoadedFlag -eq $false) { $state = "выгружена" } elseif ($s.LoadedFlag -eq $true) { $state = "idle" } else { $state = "—" }
  }
  $s.State = $state
  $s.Phase = [string](Get-Field $live "phase")
  $s.Queued = Get-Field $live "queued"
  $s.IsGen = ($state -eq "generating")
  $s.Active = $s.IsGen -or ($null -ne $s.Queued -and [double]$s.Queued -gt 0)
  if ($s.IsGen) { $s.Busy = 1000.0 + [double](Pick $s.Queued 0) } elseif ($null -ne $s.Queued) { $s.Busy = [double]$s.Queued }
  $s.Loaded = $true
  if ($s.LoadedFlag -eq $false -or $state -eq "выгружена") { $s.Loaded = $false }
  $s.SupportsTps = $true

  $tps = Get-Field $live "tok_s"; $tpsMean = Get-Field $live "tok_s_mean"; $pre = Get-Field $live "prefill_tok_s_mean"
  $s.LastTps = Pick (Get-Field $last "decode_tok_s") (Get-Field $stLast "predicted_per_second")
  if ($s.IsGen -and $null -ne $tps) {
    $s.MainTps = $tps; $s.Live = $true; $s.MeanTps = Pick $tpsMean (Get-Field $hw "tok_s_mean")
  } else {
    $s.MainTps = $s.LastTps; $s.Live = $false; $s.MeanTps = $tpsMean
  }
  $s.WindowS = Get-Field $live "tok_s_window_s"
  if ($null -ne $pre -and [double]$pre -gt 0) { $s.Prefill = $pre } else { $s.Prefill = Pick (Get-Field $stLast "prompt_per_second") $null }

  $s.Prompt = Get-Field $live "prompt_tokens"; $s.Reused = Get-Field $live "reused"
  $s.Gen = Get-Field $live "generated"; $s.MaxTok = Get-Field $live "max_tokens"; $s.Elapsed = Get-Field $live "elapsed_s"
  if (-not $s.IsGen -and $null -ne $last) {
    $s.Prompt = Pick (Get-Field $last "prompt_tokens") $s.Prompt
    $s.Reused = Pick (Get-Field $last "reused") $s.Reused
    $s.Gen = Pick (Get-Field $last "output_tokens") $s.Gen
    $s.Elapsed = Pick (Get-Field $last "duration_s") $s.Elapsed
    $s.MaxTok = $null
  }
  if ($null -eq $s.Prompt -and $null -ne $stLast) {
    $pn = Get-Field $stLast "prompt_n"; $cn = Get-Field $stLast "cache_n"
    if ($null -ne $pn) { $s.Prompt = [double]$pn + [double](Pick $cn 0); $s.Reused = $cn }
  }

  $s.ExpertSlots = Get-Field $eng "expert_slots"; $s.CacheMib = Get-Field $eng "expert_cache_mib"
  $s.VramFree = Get-Field $eng "vram_free_mib"; $s.Reserve = Get-Field $eng "reserve_mib"
  $s.Drafting = [string](Get-Field $eng "drafting")
  $s.DraftAcc = Get-Field $tot "drafts_accepted"; $s.DraftOff = Get-Field $tot "drafts_offered"
  if ($null -eq $s.DraftAcc -and $null -ne $stLast) { $s.DraftAcc = Get-Field $stLast "draft_n_accepted"; $s.DraftOff = Get-Field $stLast "draft_n" }
  $s.LastDraftAcc = Get-Field $last "drafts_accepted"; $s.LastDraftOff = Get-Field $last "drafts_offered"

  $s.GpuUtil = Get-Field $hw "gpu_util"; $s.GpuTemp = Get-Field $hw "gpu_temp"; $s.GpuPower = Get-Field $hw "gpu_power"
  $s.MemUsed = Get-Field $hw "gpu_mem_used"; $s.MemTotal = Get-Field $hw "gpu_mem_total"
  $s.Cpu = Get-Field $hw "cpu"; $s.RamUsed = Get-Field $hw "ram_used"; $s.RamTotal = Get-Field $hw "ram_total"
  if ($null -eq $s.GpuUtil -and $null -ne $stGpu) {
    $s.GpuUtil = Get-Field $stGpu "util_pct"; $s.GpuTemp = Get-Field $stGpu "temp_c"; $s.GpuPower = Get-Field $stGpu "power_w"
    $s.MemUsedMib = Get-Field $stGpu "used_mib"; $s.MemTotalMib = Get-Field $stGpu "total_mib"
  }
  if ($null -eq $s.RamUsed -and $null -ne $stRam) { $s.RamUsedGib = Get-Field $stRam "used_gib"; $s.RamTotalGib = Get-Field $stRam "total_gib" }
  $s.TotReq = Get-Field $tot "requests"; if ($null -eq $s.TotReq -and $null -ne $stAct) { $s.TotReq = Get-Field $stAct "requests" }
  $s.TotOut = Get-Field $tot "output_tokens"; $s.TotIn = Get-Field $tot "prompt_tokens"

  $vals = $null
  if ($null -ne $hist) {
    $hTok = Get-Field $hist "tok_s"
    if ($null -ne $hTok) {
      $arr = @($hTok | ForEach-Object { try { [double]$_ } catch { 0.0 } })
      if ($arr.Count -ge 2) { $vals = $arr }
    }
  }
  $s.Hist = $vals
  return $s
}
function Get-OllamaSnapshot($desc) {
  $s = New-BaseSnap $desc
  $ver = Invoke-HttpJson ($desc.Url + "/api/version") 1200
  $ps = Invoke-HttpJson ($desc.Url + "/api/ps") 1300
  if ($null -eq $ver -and $null -eq $ps) { return $s }
  $s.Online = $true
  $s.Version = [string](Pick (Get-Field $ver "version") (Get-Field $ps "version"))
  $models = @()
  $psModels = Get-Field $ps "models"
  $psKnown = ($null -ne $ps -and $psModels -is [System.Collections.IList])
  $s.PsKnown = $psKnown
  if ($psKnown) {
    foreach ($m in @(Get-List $psModels)) {
      if ($null -eq $m) { continue }
      $det = Get-Field $m "details"
      $models += @{
        Name = [string](Pick (Get-Field $m "name") (Get-Field $m "model"))
        Size = Get-Field $m "size"; Vram = Pick (Get-Field $m "size_vram") (Get-Field $m "size")
        Context = Get-Field $m "context_length"; Expires = Get-Field $m "expires_at"
        Family = [string](Get-Field $det "family"); Params = [string](Get-Field $det "parameter_size")
        Quant = [string](Get-Field $det "quantization_level"); Format = [string](Get-Field $det "format")
      }
    }
  }
  $s.Models = @($models)
  $s.Loaded = ($models.Count -gt 0)
  $s.Active = $false
  $s.Busy = 0.0
  $s.SupportsTps = $false
  $s.RunnerObserved = $false
  # Newer Ollama builds spawn a private llama-server per resident model. Its public
  # /slots endpoint is the only honest source of live decode counts for Ollama;
  # /api/ps itself has no busy flag or token-rate field.
  $childSlots = @(); $slotBusy = 0; $activeDecodedSum = 0.0; $activeDecodedCount = 0
  $allDecodedSum = 0.0; $allDecodedCount = 0
  $promptMax = 0.0; $activeProcessedSum = 0.0; $activeProcessedCount = 0; $cacheHit = 0.0
  foreach ($cu in @($desc.ChildUrls)) {
    $sr = Invoke-HttpJson ([string]$cu + "/slots") 350
    if ($null -eq $sr) { continue }
    $s.RunnerObserved = $true
    foreach ($slot in @(Get-List $sr)) {
      if ($null -eq $slot) { continue }
      $processing = [bool](Get-Field $slot "is_processing")
      $next = Get-Field $slot "next_token"
      # Ollama 0.34's bundled runner returns next_token as a one-element array,
      # while standalone llama.cpp returns an object. Unwrap the list explicitly.
      if ($next -is [System.Collections.IList] -and $next -isnot [string]) {
        $nextItems = @($next)
        if ($nextItems.Count -gt 0) { $next = $nextItems[0] } else { $next = $null }
      }
      $prompt = Get-Field $slot "n_prompt_tokens"; $proc = Get-Field $slot "n_prompt_tokens_processed"; $c = Get-Field $slot "n_prompt_tokens_cache"
      $decoded = Get-Field $next "n_decoded"
      $childSlots += @{ Id = Get-Field $slot "id"; Processing = $processing; Prompt = $prompt; Processed = $proc; Cache = $c; Decoded = $decoded; HasNext = [bool](Get-Field $next "has_next_token"); Remain = Get-Field $next "n_remain" }
      if ($processing) {
        $slotBusy++
        if ($null -ne $decoded) { try { $activeDecodedSum += [double]$decoded; $activeDecodedCount++ } catch { } }
      }
      if ($null -ne $prompt) { try { if ([double]$prompt -gt $promptMax) { $promptMax = [double]$prompt } } catch { } }
      if ($null -ne $proc -and $processing) { try { $activeProcessedSum += [double]$proc; $activeProcessedCount++ } catch { } }
      if ($null -ne $c -and $processing) { try { $cacheHit += [double]$c } catch { } }
      if ($null -ne $decoded) { try { $allDecodedSum += [double]$decoded; $allDecodedCount++ } catch { } }
    }
  }
  if ($s.RunnerObserved) {
    $s.SupportsTps = $true
    $s.SlotsKnown = $true
    $s.Slots = @($childSlots)
    $s.TotalSlots = $childSlots.Count
    $s.BusyCount = $slotBusy
    if ($slotBusy -gt 0) {
      if ($activeDecodedCount -eq $slotBusy) { $s.DecodeTotal = $activeDecodedSum } else { $s.DecodeTotal = $null }
    } elseif ($allDecodedCount -gt 0) { $s.DecodeTotal = $allDecodedSum } else { $s.DecodeTotal = $null }
    $s.PromptTokens = if ($promptMax -gt 0) { $promptMax } else { $null }
    if ($slotBusy -gt 0) {
      if ($activeProcessedCount -eq $slotBusy) { $s.PromptProcessed = $activeProcessedSum } else { $s.PromptProcessed = $null }
    } else { $s.PromptProcessed = $null }
    $s.PromptCache = if ($slotBusy -gt 0) { $cacheHit } else { $null }
    $s.Active = ($slotBusy -gt 0)
    if ($s.Active) { $s.Busy = 100.0 * $slotBusy + $(if ($null -ne $s.DecodeTotal) { [double]$s.DecodeTotal / 1000000.0 } else { 0.0 }) }
  }
  return $s
}
function Get-ComfySnapshot($desc) {
  $s = New-BaseSnap $desc
  $stats = Invoke-HttpJson ($desc.Url + "/system_stats") 1500
  $queue = Invoke-HttpJson ($desc.Url + "/queue") 1300
  if ($null -eq $stats -and $null -eq $queue) { return $s }
  $s.Online = $true
  $sys = Get-Field $stats "system"
  $s.Version = [string](Get-Field $sys "comfyui_version")
  $s.RamTotal = Get-Field $sys "ram_total"; $s.RamFree = Get-Field $sys "ram_free"
  $py = [string](Get-Field $sys "python_version")
  if ($py -match '^(\S+)') { $s.Python = $Matches[1] } else { $s.Python = $py }
  $s.Torch = [string](Get-Field $sys "pytorch_version")
  $devs = @()
  foreach ($d in @(Get-List (Get-Field $stats "devices"))) {
    if ($null -eq $d) { continue }
    $devs += @{
      Name = [string](Get-Field $d "name"); Type = [string](Get-Field $d "type"); Index = Get-Field $d "index"
      VramTotal = Get-Field $d "vram_total"; VramFree = Get-Field $d "vram_free"
      TorchTotal = Get-Field $d "torch_vram_total"; TorchFree = Get-Field $d "torch_vram_free"
    }
  }
  $s.Devices = @($devs)
  $queueRunning = Get-Field $queue "queue_running"
  $queuePending = Get-Field $queue "queue_pending"
  $s.QueueKnown = ($null -ne $queue -and $queueRunning -is [System.Collections.IList] -and $queuePending -is [System.Collections.IList])
  if ($s.QueueKnown) {
    $s.Running = @(Get-List $queueRunning).Count
    $s.Pending = @(Get-List $queuePending).Count
  } else {
    $s.Running = $null; $s.Pending = $null
  }
  $s.Active = ($s.QueueKnown -and $s.Running -gt 0)
  if ($s.Active) { $s.Busy = 100.0 * $s.Running + [double]$s.Pending } else { $s.Busy = 0.0 }
  $s.Loaded = $false
  $s.SupportsTps = $false
  return $s
}
function Get-LlamaSnapshot($desc) {
  $s = New-BaseSnap $desc
  $props = Invoke-HttpJson ($desc.Url + "/props") 1200
  $slotsRaw = Invoke-HttpJson ($desc.Url + "/slots") 1300
  if ($null -eq $props -and $null -eq $slotsRaw) { return $s }
  $s.Online = $true
  $rawModel = [string](Pick (Get-Field $props "model_alias") (Get-Field $props "model_path"))
  $s.Model = $rawModel
  $s.ModelName = Get-ShortModelName $rawModel
  $s.ModelFile = Get-ShortModelName ([string](Get-Field $props "model_path"))
  $s.Quant = [string](Get-Field $props "model_ftype")
  $dgs = Get-Field $props "default_generation_settings"
  $ctx = Pick (Get-Field $props "n_ctx") (Get-Field $dgs "n_ctx")
  $s.Ctx = $ctx
  $slots = @()
  $busyCount = 0; $activeDecodedSum = 0.0; $activeDecodedCount = 0
  $allDecodedSum = 0.0; $allDecodedCount = 0; $promptMax = 0.0; $activeProcessedSum = 0.0; $activeProcessedCount = 0; $cache = 0.0
  foreach ($slot in @(Get-List $slotsRaw)) {
    if ($null -eq $slot) { continue }
    $processing = [bool](Get-Field $slot "is_processing")
    $next = Get-Field $slot "next_token"
    $prompt = Get-Field $slot "n_prompt_tokens"; $proc = Get-Field $slot "n_prompt_tokens_processed"; $c = Get-Field $slot "n_prompt_tokens_cache"
    $decoded = Get-Field $next "n_decoded"
    $rec = @{ Id = Get-Field $slot "id"; Processing = $processing; Prompt = $prompt; Processed = $proc; Cache = $c; Decoded = $decoded; HasNext = [bool](Get-Field $next "has_next_token"); Remain = Get-Field $next "n_remain" }
    $slots += $rec
    if ($processing) {
      $busyCount++
      if ($null -ne $decoded) { try { $activeDecodedSum += [double]$decoded; $activeDecodedCount++ } catch { } }
    }
    if ($null -ne $prompt) { try { if ([double]$prompt -gt $promptMax) { $promptMax = [double]$prompt } } catch { } }
    if ($null -ne $proc -and $processing) { try { $activeProcessedSum += [double]$proc; $activeProcessedCount++ } catch { } }
    if ($null -ne $c -and $processing) { try { $cache += [double]$c } catch { } }
    if ($null -ne $decoded) { try { $allDecodedSum += [double]$decoded; $allDecodedCount++ } catch { } }
  }
  $s.Slots = @($slots)
  $s.SlotsKnown = ($null -ne $slotsRaw)
  $total = Pick (Get-Field $props "total_slots") $slots.Count
  $s.TotalSlots = $total
  $s.BusyCount = $busyCount
  if ($busyCount -gt 0) {
    if ($activeDecodedCount -eq $busyCount) { $s.DecodeTotal = $activeDecodedSum } else { $s.DecodeTotal = $null }
  } elseif ($allDecodedCount -gt 0) { $s.DecodeTotal = $allDecodedSum } else { $s.DecodeTotal = $null }
  $s.PromptTokens = if ($promptMax -gt 0) { $promptMax } else { $null }
  if ($busyCount -gt 0) {
    if ($activeProcessedCount -eq $busyCount) { $s.PromptProcessed = $activeProcessedSum } else { $s.PromptProcessed = $null }
  } else { $s.PromptProcessed = $null }
  $s.PromptCache = if ($busyCount -gt 0) { $cache } else { $null }
  $s.Active = ($busyCount -gt 0)
  if ($s.Active) { $s.Busy = 100.0 * $busyCount + $(if ($null -ne $s.DecodeTotal) { [double]$s.DecodeTotal / 1000000.0 } else { 0.0 }) } else { $s.Busy = 0.0 }
  $s.Loaded = $true
  $s.SupportsTps = $true
  return $s
}
# Consume one official `lms log stream --stats --json` line. Only numeric stats are copied;
# data.output (generated text) is transient and never returned, rendered, logged or saved.
function Update-LmLogState($state, [string]$line) {
  if (-not $line -or -not $line.Trim()) { return }
  try {
    $msg = $line | ConvertFrom-Json
    $data = $msg.data
    if ($null -eq $data -or [string]$data.type -ne "llm.prediction.output") { return }
    $st = $data.stats
    if ($null -eq $st) { return }
    # Every numeric field except stopReason is optional in official LM Studio stats.
    # Start each completed answer from a clean slate; only cumulative mean inputs persist.
    $state.LmTtftSec = $null
    $state.LmPromptTokens = $null
    $state.LmPredictedTokens = $null
    $state.LmTotalTokens = $null
    $state.LmTotalTimeSec = $null
    $state.LmStopReason = [string]$st.stopReason
    $validTps = $false
    if ($null -ne $st.tokensPerSecond) {
      try {
        $v = [double]$st.tokensPerSecond
        if ($v -gt 0 -and $v -lt 100000) {
          $state.LmLastTps = $v
          $state.LmTpsSum = [double]$state.LmTpsSum + $v
          $state.LmTpsCount = [int]$state.LmTpsCount + 1
          $validTps = $true
        }
      } catch { }
    }
    # The official field is optional. A completed answer without it must not
    # inherit the previous answer's rate in last-answer UI or history.
    if (-not $validTps) { $state.LmLastTps = $null }
    if ($null -ne $st.timeToFirstTokenSec) { try { $state.LmTtftSec = [double]$st.timeToFirstTokenSec } catch { } }
    if ($null -ne $st.promptTokensCount) { try { $state.LmPromptTokens = [double]$st.promptTokensCount } catch { } }
    if ($null -ne $st.predictedTokensCount) { try { $state.LmPredictedTokens = [double]$st.predictedTokensCount } catch { } }
    if ($null -ne $st.totalTokensCount) { try { $state.LmTotalTokens = [double]$st.totalTokensCount } catch { } }
    if ($null -ne $st.totalTimeSec) { try { $state.LmTotalTimeSec = [double]$st.totalTimeSec } catch { } }
    $state.LmStatsCount = [int]$state.LmStatsCount + 1
    $state.LmSeq = [int]$state.LmSeq + 1
    $state.LmLogError = ""
  } catch { }
}
function Get-LmStudioSnapshot($desc) {
  $s = New-BaseSnap $desc
  if ($script:LmStatsShared) { $script:LmStatsShared["LmServerOnline"] = $false }
  $models = @(); $loaded = 0; $stateKnown = $false
  $loadedInstanceIds = @()
  $v1 = Invoke-HttpJson ($desc.Url + "/api/v1/models") 1300
  if (Test-LmStudioV1Shape $v1) {
    $s.Online = $true
    $s.ApiVersion = "v1"
    foreach ($m in @(Get-List (Get-Field $v1 "models"))) {
      if ($null -eq $m) { continue }
      $instances = @(Get-List (Get-Field $m "loaded_instances"))
      $isLoaded = $instances.Count -gt 0
      $stateValue = if ($isLoaded) { "loaded" } else { "not-loaded" }
      $stateKnown = $true
      $loadedCtx = $null; $instCtx = $null
      $instanceIds = @()
      if ($instances.Count -gt 0) {
        $loaded++
        $firstInst = $true
        foreach ($inst in $instances) {
          $iid = [string](Get-Field $inst "id")
          if ($iid) { $instanceIds += $iid; $loadedInstanceIds += $iid }
          if ($firstInst) {
            $cfg = Get-Field $inst "config"
            $loadedCtx = Get-Field $cfg "context_length"
            $firstInst = $false
          }
        }
      }
      $quantObj = Get-Field $m "quantization"
      $quantName = ""
      if ($quantObj -is [string]) { $quantName = [string]$quantObj } else { $quantName = [string](Get-Field $quantObj "name") }
      $models += @{
        Id = [string](Pick (Pick (Get-Field $m "display_name") (Get-Field $m "key")) (Get-Field $m "id")); State = $stateValue; Type = [string](Get-Field $m "type")
        Arch = [string](Get-Field $m "architecture"); Quant = $quantName; MaxCtx = Get-Field $m "max_context_length"
        LoadedCtx = $loadedCtx; Size = Get-Field $m "size_bytes"; Publisher = [string](Get-Field $m "publisher"); Instances = $instances.Count; InstanceIds = $instanceIds
      }
    }
  } else {
    $r = Invoke-HttpJson ($desc.Url + "/api/v0/models") 1300
    if ($null -eq $r) { return $s }
    $s.Online = $true
    $s.ApiVersion = "v0"
    foreach ($m in @(Get-List (Get-Field $r "data"))) {
      if ($null -eq $m) { continue }
      $stateValue = [string](Get-Field $m "state")
      if ($stateValue) { $stateKnown = $true }
      $isLoaded = $stateValue -ieq "loaded"
      if ($isLoaded) { $loaded++ }
      $q = Get-Field $m "quantization"
      $qName = ""
      if ($q -is [string]) { $qName = [string]$q } elseif ($null -ne $q) { $qName = [string](Get-Field $q "name") }
      if (-not $qName) { $qName = [string](Get-Field $m "quantization_type") }
      $models += @{
        Id = [string](Pick (Get-Field $m "id") (Get-Field $m "model")); State = $stateValue; Type = [string](Get-Field $m "type"); Arch = [string](Get-Field $m "arch")
        Quant = $qName; MaxCtx = Get-Field $m "max_context_length"; LoadedCtx = Get-Field $m "loaded_context_length"
        Size = Pick (Get-Field $m "size_bytes") (Get-Field $m "size"); Publisher = [string](Get-Field $m "publisher"); Instances = if ($isLoaded) { 1 } else { 0 }; InstanceIds = @()
      }
    }
  }
  $s.Models = @($models)
  $s.LoadedCount = $loaded
  $s.TotalCount = $models.Count
  $s.StateKnown = $stateKnown
  $s.Loaded = ($stateKnown -and $loaded -gt 0)
  $s.Active = $false
  $s.Busy = 0.0
  $s.SupportsTps = $false
  $s.LoadedInstanceIds = @($loadedInstanceIds)
  # Optional official LM Studio CLI enrichment. REST stays the zero-install baseline.
  $s.CliAvailable = $false; $s.CliObserved = $false; $s.CliStatus = ""; $s.CliQueued = $null
  $lms = Resolve-LmsCliPath
  if ($lms -and $s.Online) {
    $s.CliAvailable = $true
    $psRaw = Invoke-CliJson $lms "ps --json" 2800
    if ($null -ne $psRaw) {
      $entries = @(Get-List $psRaw)
      $matched = @(); $queuedSum = 0; $sawQueue = $false
      foreach ($e in $entries) {
        if ($null -eq $e) { continue }
        $ident = [string](Get-Field $e "identifier")
        if (-not $ident -or ($loadedInstanceIds -notcontains $ident)) { continue }
        $matched += $e
        $q = Get-Field $e "queued"
        if ($null -ne $q) { try { $queuedSum += [int]$q; $sawQueue = $true } catch { } }
      }
      if ($matched.Count -gt 0) {
        $s.CliObserved = $true
        $primary = $matched[0]
        foreach ($e in $matched) {
          $st = [string](Get-Field $e "status")
          if ($st -and $st -ine "idle") { $primary = $e; break }
        }
        $s.CliStatus = [string](Get-Field $primary "status")
        if ($sawQueue) { $s.CliQueued = $queuedSum }
        if (($s.CliStatus -and $s.CliStatus -ine "idle") -or ($sawQueue -and $queuedSum -gt 0)) {
          $s.Active = $true
          $s.Busy = 1000.0 + $(if ($sawQueue) { [double]$queuedSum } else { 0.0 })
        }
      }
    }
  }
  $sh = $script:LmStatsShared
  if ($sh) {
    $sh["LmServerOnline"] = [bool]$s.Online
    $seq = $sh["LmSeq"]
    if ($null -ne $seq -and [int]$seq -gt 0) {
      $s.CompletedSeq = [int]$seq
      $s.CompletedTps = $sh["LmLastTps"]
      $sum = $sh["LmTpsSum"]; $cnt = $sh["LmTpsCount"]
      if ($null -ne $sum -and $null -ne $cnt -and [int]$cnt -gt 0) { $s.CompletedMeanTps = [double]$sum / [double]$cnt } else { $s.CompletedMeanTps = $null }
      $s.CompletedTtft = $sh["LmTtftSec"]
      $s.CompletedPromptTokens = $sh["LmPromptTokens"]
      $s.CompletedPredictedTokens = $sh["LmPredictedTokens"]
      $s.CompletedTotalTokens = $sh["LmTotalTokens"]
      $s.CompletedTotalTime = $sh["LmTotalTimeSec"]
      $s.CompletedStopReason = $sh["LmStopReason"]
      $s.CompletedCount = $sh["LmStatsCount"]
    }
  }
  return $s
}
function Update-OpenAiRuntimeMetrics($s, [string]$metricsText, [string]$url) {
  if (-not $metricsText) { return }
  $metrics = ConvertFrom-PrometheusText $metricsText
  $isVllm = $metricsText -match '(?m)^(?:#\s+(?:HELP|TYPE)\s+)?vllm:'
  $isSglang = $metricsText -match '(?m)^(?:#\s+(?:HELP|TYPE)\s+)?sglang:'
  $owners = @($s.Models | ForEach-Object { ([string]$_.Owner).ToLowerInvariant() })
  if ($isVllm) {
    if ($owners -notcontains "vllm") {
      if ($owners.Count -gt 0) { $s.TelemetryWarning = "vllm: метрики найдены, но /v1/models не подтверждает owned_by=vllm — телеметрия не подключена" }
      return
    }
    $s.EngineFlavor = "vllm"
    $running = Get-PromSum $metrics "vllm:num_requests_running"
    $waiting = Get-PromSum $metrics "vllm:num_requests_waiting"
    $generation = Get-PromSum $metrics "vllm:generation_tokens_total"
    $prompt = Get-PromSum $metrics "vllm:prompt_tokens_total"
    $cached = Get-PromSum $metrics "vllm:prompt_tokens_cached_total"
    $kv = Get-PromMax $metrics "vllm:kv_cache_usage_perc"
    $ttftSum = Get-PromSum $metrics "vllm:time_to_first_token_seconds_sum"
    $ttftCount = Get-PromSum $metrics "vllm:time_to_first_token_seconds_count"
    if ($null -ne $running) { $s.VllmRunning = $running; $s.Loaded = $true; $s.Active = ($running -gt 0) }
    if ($null -ne $waiting) { $s.VllmWaiting = $waiting }
    if ($s.Active) { $s.Busy = 1000.0 + [double]$running * 100.0 + [double](Pick $waiting 0) }
    if ($null -ne $generation) { $s.DecodeTotal = $generation; $s.SupportsTps = $true }
    if ($null -ne $prompt) {
      $s.PromptTokensTotal = $prompt
      if ($null -ne $cached -and $cached -le $prompt) {
        $s.PromptCachedTotal = $cached; $s.PromptProcessed = $prompt - $cached; $s.PromptIncludesCache = $false
      } else {
        $s.PromptCachedTotal = $null; $s.PromptProcessed = $prompt; $s.PromptIncludesCache = $true
      }
    }
    if ($null -ne $kv) { if ($kv -le 1.0) { $s.KvCachePerc = $kv * 100.0 } else { $s.KvCachePerc = $kv } }
    if ($null -ne $ttftSum -and $null -ne $ttftCount -and $ttftCount -gt 0) {
      $s.TtftSum = $ttftSum; $s.TtftCount = $ttftCount; $s.TtftMeanSec = $ttftSum / $ttftCount
    }
    $s.CumulativeCounters = $true
    $s.RuntimeSource = "vLLM /metrics"
    return
  }
  if ($isSglang) {
    if ($owners -notcontains "sglang") {
      if ($owners.Count -gt 0) { $s.TelemetryWarning = "sglang: метрики найдены, но /v1/models не подтверждает owned_by=sglang — телеметрия не подключена" }
      return
    }
    $s.EngineFlavor = "sglang"
    $s.RuntimeSource = "SGLang /metrics"
  }
}
function Update-SglangLoads($s, $resp) {
  if ($null -eq $resp) { return $false }
  $s.EngineFlavor = "sglang"
  $version = Get-Field $resp "version"
  if ($version -is [string]) { $s.Version = $version }
  $accelerator = Get-Field $resp "accelerator"
  if ($accelerator -is [string]) { $s.SglangAccelerator = $accelerator }
  $loadsVal = Get-Field $resp "loads"
  if ($null -eq $loadsVal) {
    if ($resp -is [System.Collections.IList] -or $resp -is [string]) { $loadsVal = $resp }
    elseif ($null -ne (Get-Field $resp "num_running_reqs") -or $null -ne (Get-Field $resp "dp_rank")) { $loadsVal = @($resp) }
  }
  $loads = @(Get-List $loadsVal)
  if ($loads.Count -eq 0) { return $false }
  $running = 0.0; $waiting = 0.0; $seenRunning = $false; $seenWaiting = $false
  $decoded = 0.0; $seenDecoded = $false; $prefill = 0.0; $seenPrefill = $false
  $usedTokens = 0.0; $capTokens = 0.0; $seenUsed = $false; $seenCap = $false
  $reportedTps = 0.0; $seenReported = $false
  $cacheHit = 0.0; $seenCache = $false
  $tokenUsageMax = 0.0; $seenTokenUsage = $false
  $weightGB = 0.0; $kvGB = 0.0; $seenMem = $false
  foreach ($load in $loads) {
    if ($null -eq $load) { continue }
    $v = Get-Field $load "num_running_reqs"
    if ($null -ne $v) { try { $running += [double]$v; $seenRunning = $true } catch { } }
    $v = Get-Field $load "num_waiting_reqs"
    if ($null -ne $v) { try { $waiting += [double]$v; $seenWaiting = $true } catch { } }
    $v = Get-Field $load "total_prefill_uncached_tokens"
    if ($null -ne $v) { try { $prefill += [double]$v; $seenPrefill = $true } catch { } }
    $moments = Get-Field $load "decode_moments"
    if ($moments -is [System.Collections.IList] -and $moments.Count -ge 6) {
      try { $decoded += [double]$moments[5]; $seenDecoded = $true } catch { }
    }
    $v = Get-Field $load "num_used_tokens"
    if ($null -ne $v) { try { $usedTokens += [double]$v; $seenUsed = $true } catch { } }
    $v = Get-Field $load "max_total_num_tokens"
    if ($null -ne $v) { try { $capTokens += [double]$v; $seenCap = $true } catch { } }
    $v = Get-Field $load "gen_throughput"
    if ($null -ne $v) { try { $g = [double]$v; if ($g -ge 0) { $reportedTps += $g; $seenReported = $true } } catch { } }
    $v = Get-Field $load "cache_hit_rate"
    if ($null -ne $v) { try { $c = [double]$v; if ($c -gt $cacheHit) { $cacheHit = $c }; $seenCache = $true } catch { } }
    $v = Get-Field $load "token_usage"
    if ($null -ne $v) { try { $tu = [double]$v; if ($tu -gt $tokenUsageMax) { $tokenUsageMax = $tu }; $seenTokenUsage = $true } catch { } }
    $mem = Get-Field $load "memory"
    if ($null -ne $mem) {
      $w = Get-Field $mem "weight_gb"; $k = Get-Field $mem "kv_cache_gb"
      if ($null -ne $w) { try { $weightGB += [double]$w; $seenMem = $true } catch { } }
      if ($null -ne $k) { try { $kvGB += [double]$k; $seenMem = $true } catch { } }
    }
  }
  if (-not $seenRunning) { return $false }
  $s.SglangRunning = $running
  if ($seenWaiting) { $s.SglangWaiting = $waiting }
  $s.Loaded = $true
  $s.Active = ($running -gt 0)
  if ($s.Active) { $s.Busy = 1000.0 + $running * 100.0 + $(if ($seenWaiting) { $waiting } else { 0.0 }) }
  if ($seenPrefill) { $s.PromptProcessed = $prefill; $s.PromptIncludesCache = $false }
  if ($seenDecoded) { $s.DecodeTotal = $decoded }
  if ($seenDecoded -or $seenPrefill) { $s.SupportsTps = $true }
  if ($seenReported -and $seenRunning) { $s.SglangReportedTps = $reportedTps }
  if ($seenUsed) { $s.SglangTokensUsed = $usedTokens }
  if ($seenCap) { $s.SglangTokensCapacity = $capTokens }
  if ($seenUsed -and $seenCap -and $capTokens -gt 0) { $s.KvCachePerc = 100.0 * $usedTokens / $capTokens }
  elseif ($seenTokenUsage) { if ($tokenUsageMax -le 1.0) { $s.KvCachePerc = $tokenUsageMax * 100.0 } else { $s.KvCachePerc = $tokenUsageMax } }
  if ($seenCache) { $c = $cacheHit; if ($c -le 1.0) { $s.SglangCacheHitPerc = $c * 100.0 } else { $s.SglangCacheHitPerc = $c } }
  if ($seenMem) { $s.SglangMemoryWeightGB = $weightGB; $s.SglangMemoryKvGB = $kvGB }
  $s.CumulativeCounters = $true
  $s.CumulativePeriodicCounters = $true
  $s.RuntimeSource = "SGLang /v1/loads?include=all"
  return $true
}
function Get-OpenAiSnapshot($desc) {
  $s = New-BaseSnap $desc
  $r = Invoke-HttpJson ($desc.Url + "/v1/models") 2000
  if ($null -eq $r) { return $s }
  $s.Online = $true
  $models = @()
  foreach ($m in @(Get-List (Get-Field $r "data"))) {
    if ($null -eq $m) { continue }
    if ($m -is [string]) { $models += @{ Id = $m; Owner = "" }; continue }
    $models += @{
      Id = [string](Pick (Pick (Get-Field $m "id") (Get-Field $m "name")) (Get-Field $m "model"))
      Owner = [string](Get-Field $m "owned_by")
      Ctx = Pick (Pick (Get-Field $m "context_length") (Get-Field $m "max_model_len")) (Get-Field $m "max_context_length")
    }
  }
  $s.Models = @($models)
  $s.Loaded = $false
  $s.Active = $false
  $s.Busy = 0.0
  $s.SupportsTps = $false
  if ($models.Count -gt 0) { $s.Model = [string]$models[0].Id }
  $metricsText = Invoke-HttpText ($desc.Url + "/metrics") 2500
  if ($metricsText) { Update-OpenAiRuntimeMetrics $s $metricsText $desc.Url }
  $owners = @($models | ForEach-Object { ([string]$_.Owner).ToLowerInvariant() })
  $sglangHint = ($s.EngineFlavor -eq "sglang" -or ($s.Name -eq "SGLang" -and $owners -contains "sglang"))
  if ($sglangHint) {
    $s.EngineFlavor = "sglang"
    $loadsResp = Invoke-HttpJson ($desc.Url + "/v1/loads?include=all") 2500
    if ($null -eq $loadsResp) { $loadsResp = Invoke-HttpJson ($desc.Url + "/v1/loads") 1100 }
    if ($null -eq $loadsResp) { $loadsResp = Invoke-HttpJson ($desc.Url + "/get_load") 900 }
    if ($null -ne $loadsResp) { [void](Update-SglangLoads $s $loadsResp) }
  }
  if ($s.EngineFlavor -eq "vllm") {
    if ($null -eq $script:OpenAiVersionCache) { $script:OpenAiVersionCache = @{} }
    if (-not $script:OpenAiVersionCache.ContainsKey([string]$desc.Url) -or -not $script:OpenAiVersionCache[[string]$desc.Url]) {
      $cachedVersion = ""
      $version = Invoke-HttpJson ($desc.Url + "/version") 900
      if ($null -ne $version) {
        $v = Pick (Get-Field $version "version") $version
        if ($v -is [string] -or $v -is [double] -or $v -is [int]) { $cachedVersion = [string]$v }
      }
      if ($cachedVersion) { $script:OpenAiVersionCache[[string]$desc.Url] = $cachedVersion }
    }
    $s.Version = [string]$script:OpenAiVersionCache[[string]$desc.Url]
  }
  return $s
}
function Get-ProcessSnapshot($desc) {
  $s = New-BaseSnap $desc
  $p = $desc.Proc
  $s.Online = $true
  $s.ExeName = [string](Get-Field $p "Name")
  $s.WorkingSetBytes = Get-Field $p "WorkingSetSize"
  $cmd = [string](Get-Field $p "CommandLine")
  $m = [regex]::Match($cmd, '(?i)(?:^|\s)(?:--model|--model-path|-m)(?:\s+|=)(?:"([^"]+)"|(\S+))')
  if ($m.Success) {
    $raw = $m.Groups[1].Value; if (-not $raw) { $raw = $m.Groups[2].Value }
    $s.ModelHint = Get-ShortModelName $raw
  }
  if ($s.ModelHint) { $s.Model = $s.ModelHint }
  $s.Loaded = $true
  $s.Active = $false
  $s.Busy = 0.0
  $s.SupportsTps = $false
  return $s
}
function Get-EngineSnapshot($desc) {
  try {
    switch ([string]$desc.Kind) {
      "polystrata" { return Get-PolySnapshot $desc }
      "ollama" { return Get-OllamaSnapshot $desc }
      "comfyui" { return Get-ComfySnapshot $desc }
      "llamacpp" { return Get-LlamaSnapshot $desc }
      "lmstudio" { return Get-LmStudioSnapshot $desc }
      "openai" { return Get-OpenAiSnapshot $desc }
      "process" { return Get-ProcessSnapshot $desc }
      default { return New-BaseSnap $desc }
    }
  } catch {
    return New-BaseSnap $desc
  }
}
function Update-LlamaRate($snap, $state, [double]$nowSec) {
  if ($null -eq $state) {
    $state = @{ PrevN = $null; PrevTime = $null; LastTps = $null; Sum = 0.0; Count = 0; PrevProc = $null; PrevProcTime = $null; LastPrefill = $null; PrevTtftSum = $null; PrevTtftCount = $null; LastTtftMean = $null }
  }
  if (-not $state.ContainsKey("PrevProc")) { $state.PrevProc = $null; $state.PrevProcTime = $null; $state.LastPrefill = $null }
  if (-not $state.ContainsKey("PrevTtftSum")) { $state.PrevTtftSum = $null; $state.PrevTtftCount = $null; $state.LastTtftMean = $null }
  if (-not $state.ContainsKey("PrevDecodeActive")) { $state.PrevDecodeActive = $false }
  $snap.LiveTps = $null; $snap.PrefillLive = $false
  $snap.TtftWindowMeanSec = $null
  $active = ([bool]$snap.SupportsTps -and [bool]$snap.Active)
  $cumulative = [bool]$snap.CumulativeCounters
  $periodicDecode = [bool]$snap.CumulativePeriodicCounters
  $snap.Live = $false
  if (-not $cumulative) {
    # Per-task counters (llama.cpp / Ollama runner): n_decoded may only grow inside one active task.
    # Missing or reset counters are ignored; the last completed rate may remain as labelled history.
    if ($active -and $null -ne $snap.DecodeTotal -and $null -ne $state.PrevN -and $null -ne $state.PrevTime -and $nowSec -gt [double]$state.PrevTime -and [double]$snap.DecodeTotal -ge [double]$state.PrevN) {
      $dt = $nowSec - [double]$state.PrevTime
      $delta = [double]$snap.DecodeTotal - [double]$state.PrevN
      if ($dt -gt 0.05) {
        $tps = $delta / $dt
        $snap.LiveTps = $tps
        if ($delta -gt 0) {
          $state.LastTps = $tps
          $state.Sum += $tps
          $state.Count += 1
          $snap.Live = $true
          $snap.MainTps = $tps
        }
      }
    }
    if ($active -and $null -ne $snap.DecodeTotal) { $state.PrevN = $snap.DecodeTotal; $state.PrevTime = $nowSec }
    else { $state.PrevN = $null; $state.PrevTime = $null }
    if ($null -eq $snap.MainTps) { $snap.MainTps = $state.LastTps; $snap.Live = $false }
  } else {
    # Cumulative engine counters. SGLang publishes /v1/loads snapshots only every N decode steps,
    # so equal readings do not mean "zero tokens this second". Keep the timestamp of the previous
    # reading until the counter changes; then average the whole interval between changes.
    # While idle, advance the zero-rate baseline so a request starting between polls is not
    # averaged over the preceding idle time. Only a positive fresh delta is exported as live.
    if (-not $active) {
      if ($null -ne $snap.DecodeTotal) { $state.PrevN = $snap.DecodeTotal; $state.PrevTime = $nowSec }
      else { $state.PrevN = $null; $state.PrevTime = $null }
      $state.PrevDecodeActive = $false
    } elseif ($null -eq $snap.DecodeTotal) {
      $state.PrevN = $null; $state.PrevTime = $null
      $state.PrevDecodeActive = $true
    } elseif ($periodicDecode -and -not [bool]$state.PrevDecodeActive) {
      # Periodic publisher just transitioned from idle/start. Its first already-changed
      # reading may contain an unknown mix of startup/prefill and decode time; use it
      # only as the new baseline, never as a positive rate. The next publication measures normally.
      $state.PrevN = $snap.DecodeTotal; $state.PrevTime = $nowSec
      $state.PrevDecodeActive = $true
    } elseif ($null -eq $state.PrevN -or $null -eq $state.PrevTime -or $nowSec -le [double]$state.PrevTime -or [double]$snap.DecodeTotal -lt [double]$state.PrevN) {
      $state.PrevN = $snap.DecodeTotal; $state.PrevTime = $nowSec
      $state.PrevDecodeActive = $true
    } elseif ([double]$snap.DecodeTotal -gt [double]$state.PrevN) {
      $dt = $nowSec - [double]$state.PrevTime
      $delta = [double]$snap.DecodeTotal - [double]$state.PrevN
      if ($dt -gt 0.05) {
        $tps = $delta / $dt
        $state.LastTps = $tps
        $state.Sum += $tps
        $state.Count += 1
        $snap.Live = $true
        $snap.LiveTps = $tps
        $snap.MainTps = $tps
        $state.PrevN = $snap.DecodeTotal; $state.PrevTime = $nowSec
      }
      $state.PrevDecodeActive = $true
    }
    # Equal readings while active deliberately leave PrevN/PrevTime untouched.
    if (-not $snap.Live) { $snap.MainTps = $null }
  }
  $snap.LastTps = $state.LastTps
  if ($state.Count -gt 0) { $snap.MeanTps = $state.Sum / $state.Count } else { $snap.MeanTps = $null }
  # Prefill rate: n_prompt_tokens_processed rises while a prompt is being read,
  # then freezes during decode. Only a positive delta yields a new prefill sample.
  if (-not $cumulative) {
    if ($active -and $null -ne $snap.PromptProcessed -and $null -ne $state.PrevProc -and $null -ne $state.PrevProcTime -and $nowSec -gt [double]$state.PrevProcTime) {
      $pdt = $nowSec - [double]$state.PrevProcTime
      $pdelta = [double]$snap.PromptProcessed - [double]$state.PrevProc
      if ($pdt -gt 0.05 -and $pdelta -gt 0) {
        $state.LastPrefill = $pdelta / $pdt
        $snap.PrefillLive = $true
      }
    }
    if ($active -and $null -ne $snap.PromptProcessed) { $state.PrevProc = $snap.PromptProcessed; $state.PrevProcTime = $nowSec }
    else { $state.PrevProc = $null; $state.PrevProcTime = $null }
    $snap.PrefillTps = $state.LastPrefill
    $snap.Prefill = $state.LastPrefill
  } else {
    # Prefill uses the adjacent-poll interval, not the frozen decode publication timestamp:
    # official SGLang publishes prefill/idle snapshots immediately (only decode snapshots are
    # batched every N steps), and vLLM exposes prompt tokens as prefill work is accounted.
    # Keeping an old timestamp across decode would charge the previous answer's decode time
    # to the next request's prefill. A frozen counter still exports no numeric prefill.
    if (-not $active) {
      if ($null -ne $snap.PromptProcessed) { $state.PrevProc = $snap.PromptProcessed; $state.PrevProcTime = $nowSec }
      else { $state.PrevProc = $null; $state.PrevProcTime = $null }
    } elseif ($null -ne $snap.PromptProcessed) {
      if ($null -ne $state.PrevProc -and $null -ne $state.PrevProcTime -and $nowSec -gt [double]$state.PrevProcTime) {
        $pdt = $nowSec - [double]$state.PrevProcTime
        $pdelta = [double]$snap.PromptProcessed - [double]$state.PrevProc
        if ($pdt -gt 0.05 -and $pdelta -gt 0) {
          $state.LastPrefill = $pdelta / $pdt
          $snap.PrefillLive = $true
        }
      }
      $state.PrevProc = $snap.PromptProcessed; $state.PrevProcTime = $nowSec
    } else {
      $state.PrevProc = $null; $state.PrevProcTime = $null
    }
    if ($snap.PrefillLive) { $snap.PrefillTps = $state.LastPrefill; $snap.Prefill = $state.LastPrefill }
    else { $snap.PrefillTps = $null; $snap.Prefill = $null }
  }
  # vLLM TTFT histogram: each newly observed first token adds one count and its TTFT to the sum.
  # Export a window mean only on a fresh positive count delta; flat polls and resets export nothing.
  # The view may then fall back to the current cumulative lifetime mean, explicitly labelled.
  if ($snap.Kind -eq "openai" -and $null -ne $snap.TtftSum -and $null -ne $snap.TtftCount) {
    if ($null -ne $state.PrevTtftSum -and $null -ne $state.PrevTtftCount -and [double]$snap.TtftCount -gt [double]$state.PrevTtftCount -and [double]$snap.TtftSum -ge [double]$state.PrevTtftSum) {
      $ttftDeltaCount = [double]$snap.TtftCount - [double]$state.PrevTtftCount
      if ($ttftDeltaCount -gt 0) {
        $state.LastTtftMean = ([double]$snap.TtftSum - [double]$state.PrevTtftSum) / $ttftDeltaCount
        $snap.TtftWindowMeanSec = $state.LastTtftMean
      }
    }
    $state.PrevTtftSum = $snap.TtftSum; $state.PrevTtftCount = $snap.TtftCount
  }
  return $state
}


# ---- auto-selection and manual pinning --------------------------------------
function Sort-ByBusy($items, $lastActive) {
  return @($items | Sort-Object @{ Expression = { [double]$_.Busy }; Descending = $true }, @{ Expression = { if ($lastActive.ContainsKey($_.Id)) { [double]$lastActive[$_.Id] } else { 0.0 } }; Descending = $true }, @{ Expression = { Get-EngineSortKey $_ }; Descending = $false })
}
function Select-EngineId($snaps, [string]$manualId, $lastActive, [double]$nowSec) {
  $online = @($snaps | Where-Object { $_.Online })
  if ($online.Count -eq 0) { return "" }
  if ($manualId) { foreach ($s in $online) { if ($s.Id -eq $manualId) { return $manualId } } }
  $active = @($online | Where-Object { $_.Active })
  if ($active.Count -gt 0) {
    $picked = @(Sort-ByBusy $active $lastActive)[0]
    return [string]$picked.Id
  }
  $recent = @($online | Where-Object { $lastActive.ContainsKey($_.Id) -and ($nowSec - [double]$lastActive[$_.Id]) -ge 0 -and ($nowSec - [double]$lastActive[$_.Id]) -le $script:RecentActiveWindowSec })
  if ($recent.Count -gt 0) {
    $sortedRecent = @($recent | Sort-Object @{ Expression = { [double]$lastActive[$_.Id] }; Descending = $true }, @{ Expression = { Get-EngineSortKey $_ }; Descending = $false })
    return [string]$sortedRecent[0].Id
  }
  $loaded = @($online | Where-Object { $_.Loaded })
  if ($loaded.Count -gt 0) {
    $picked = @($loaded | Sort-Object @{ Expression = { Get-EngineSortKey $_ }; Descending = $false })[0]
    return [string]$picked.Id
  }
  $picked = @($online | Sort-Object @{ Expression = { Get-EngineSortKey $_ }; Descending = $false })[0]
  return [string]$picked.Id
}
function Find-EngineByRequest([string]$requested, $online) {
  if (-not $requested) { return "" }
  $needle = $requested.Trim().ToLowerInvariant()
  foreach ($s in $online) {
    $hay = ([string]$s.Id + " " + [string]$s.Kind + " " + [string]$s.Name).ToLowerInvariant()
    if ($hay.Contains($needle)) { return [string]$s.Id }
  }
  return ""
}

# ---- view model (pure formatting; WPF only consumes it) ---------------------
function New-View {
  return @{
    Name = ""; Kind = ""; EngineId = ""; Dot = "slate"; StateTone = "slate"; State = ""; Sub = ""
    MainValue = "—"; MainUnit = ""; MainTone = "green"; Aux1 = ""; Aux2 = ""; RightLabel = ""; RightValue = "—"; RightTone = "blue"
    Details = @(); Hist = $null; Position = ""; Pinned = $false; Count = 0; Online = $true
  }
}
function New-Detail([string]$text, [string]$tone = "text") { return @{ Text = $text; Tone = $tone } }
function New-Rule { return @{ Rule = $true } }
function Format-PolyView($snap, $history) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "polystrata"; $v.EngineId = $snap.Id
  $sub = $snap.Model
  if (-not $sub) { $sub = "PolyStrata" }
  if ($snap.Version) { $sub += " · v" + $snap.Version }
  if ($null -ne $snap.Ctx) { $sub += " · ctx " + (FmtCtx $snap.Ctx) }
  $v.Sub = $sub
  $state = [string]$snap.State
  if ($state -eq "generating") { $v.Dot = "green"; $v.StateTone = "green" }
  elseif ($state -eq "idle") { $v.Dot = "slate"; $v.StateTone = "slate" }
  elseif ($state -eq "выгружена") { $v.Dot = "dim"; $v.StateTone = "slate" }
  else { $v.Dot = "amber"; $v.StateTone = "amber" }
  $v.State = $state
  if ($snap.Phase) { $v.State += " · " + $snap.Phase }
  $v.MainValue = FmtN $snap.MainTps "0.0"; $v.MainUnit = "tok/s"; $v.MainTone = "green"
  if ($snap.Live -and $snap.IsGen) {
    $v.Aux1 = "среднее " + (FmtN $snap.MeanTps "0.0")
    if ($null -ne $snap.LastTps) { $v.Aux2 = "прошлый ответ " + (FmtN $snap.LastTps "0.0") } else { $v.Aux2 = "" }
  } else {
    if ($null -ne $snap.MainTps) { $v.Aux1 = "последний ответ" } else { $v.Aux1 = "" }
    if ($null -ne $snap.MeanTps -and [double]$snap.MeanTps -gt 0) { $v.Aux2 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux2 = "" }
  }
  $v.RightLabel = "PREFILL"
  if ($null -ne $snap.Prefill -and [double]$snap.Prefill -gt 0) { $v.RightValue = (FmtRate $snap.Prefill) + " tok/s" } else { $v.RightValue = "—" }

  $a = "промпт —"
  if ($null -ne $snap.Prompt) {
    $a = "промпт " + (FmtI $snap.Prompt)
    if ($null -ne $snap.Reused -and [double]$snap.Prompt -gt 0) {
      $pct = [int][math]::Round(100.0 * [double]$snap.Reused / [double]$snap.Prompt)
      $a += " · кэш " + (FmtI $snap.Reused) + " (" + $pct + "%)"
    }
    if ($null -ne $snap.Elapsed -and $snap.IsGen) { $a += " · " + (FmtN $snap.Elapsed "0.0") + " с" }
  }
  $b = "генерация —"
  if ($null -ne $snap.Gen) {
    if ($snap.IsGen) {
      $b = "генерация " + (FmtI $snap.Gen)
      if ($null -ne $snap.MaxTok -and [double]$snap.MaxTok -gt 0) { $b += " / " + (FmtI $snap.MaxTok) }
      if ($null -ne $snap.Elapsed) { $b += " · " + (FmtN $snap.Elapsed "0.0") + " с" }
    } else {
      $b = "ответ " + (FmtI $snap.Gen) + " ток."
      if ($null -ne $snap.Elapsed) { $b += " · " + (FmtN $snap.Elapsed "0.0") + " с" }
    }
  }
  $e = "эксперты " + (FmtI $snap.ExpertSlots) + " в VRAM · кэш " + (FmtI $snap.CacheMib) + " МиБ · своб. " + (FmtI $snap.VramFree) + " МиБ · рез. " + (FmtI $snap.Reserve)
  $d = "драфты —"
  if ($null -ne $snap.DraftOff -and [double]$snap.DraftOff -gt 0 -and $null -ne $snap.DraftAcc) {
    $pct = [int][math]::Round(100.0 * [double]$snap.DraftAcc / [double]$snap.DraftOff)
    $d = "драфты " + (FmtI $snap.DraftAcc) + "/" + (FmtI $snap.DraftOff) + " (" + $pct + "%)"
  }
  if ($null -ne $snap.LastDraftOff -and [double]$snap.LastDraftOff -gt 0 -and $null -ne $snap.LastDraftAcc) {
    $pct2 = [int][math]::Round(100.0 * [double]$snap.LastDraftAcc / [double]$snap.LastDraftOff)
    $d += " · посл. " + $pct2 + "%"
  }
  if ($null -ne $snap.Queued) { $d += " · очередь " + (FmtI $snap.Queued) }
  $g = @()
  if ($null -ne $snap.GpuUtil) { $g += "GPU " + (FmtN $snap.GpuUtil "0") + "%" } else { $g += "GPU —" }
  if ($null -ne $snap.GpuTemp) { $g += (FmtN $snap.GpuTemp "0") + "°C" }
  if ($null -ne $snap.GpuPower) { $g += (FmtN $snap.GpuPower "0") + " Вт" }
  if ($null -ne $snap.MemUsed -and $null -ne $snap.MemTotal -and [double]$snap.MemTotal -gt 0) {
    $g += "VRAM " + (FmtN ([double]$snap.MemUsed / $script:GB) "0.0") + "/" + (FmtN ([double]$snap.MemTotal / $script:GB) "0.0") + " ГиБ"
  } elseif ($null -ne $snap.MemUsedMib -and $null -ne $snap.MemTotalMib -and [double]$snap.MemTotalMib -gt 0) {
    $g += "VRAM " + (FmtN ([double]$snap.MemUsedMib / 1024.0) "0.0") + "/" + (FmtN ([double]$snap.MemTotalMib / 1024.0) "0.0") + " ГиБ"
  }
  $y = @()
  if ($null -ne $snap.Cpu) { $y += "CPU " + (FmtN $snap.Cpu "0") + "%" }
  if ($null -ne $snap.RamUsed -and $null -ne $snap.RamTotal -and [double]$snap.RamTotal -gt 0) {
    $y += "RAM " + (FmtN ([double]$snap.RamUsed / $script:GB) "0.0") + "/" + (FmtN ([double]$snap.RamTotal / $script:GB) "0.0") + " ГиБ"
  } elseif ($null -ne $snap.RamUsedGib -and $null -ne $snap.RamTotalGib) {
    $y += "RAM " + (FmtN $snap.RamUsedGib "0.0") + "/" + (FmtN $snap.RamTotalGib "0.0") + " ГиБ"
  }
  if ($null -ne $snap.Uptime) { $y += "аптайм " + (FmtUptime $snap.Uptime) }
  if ($y.Count -eq 0) { $y = @("CPU/RAM —") }
  $t = @()
  if ($null -ne $snap.TotReq) { $t += "итого " + (FmtI $snap.TotReq) + " запр." }
  if ($null -ne $snap.TotOut) { $t += "выдано " + (FmtI $snap.TotOut) + " ток." }
  if ($null -ne $snap.TotIn) { $t += "вход " + (FmtI $snap.TotIn) + " ток." }
  if ($t.Count -eq 0) { $t = @("итого —") }
  $v.Details = @(
    (New-Detail $a "text"), (New-Detail $b "text"), (New-Detail $e "text"), (New-Detail $d "text"),
    (New-Rule), (New-Detail ($g -join " · ") "blue"), (New-Detail ($y -join " · ") "muted"), (New-Detail ($t -join " · ") "dim")
  )
  $vals = $snap.Hist
  if ($null -eq $vals -and $null -ne $history -and @($history).Count -ge 2) { $vals = $history }
  if ($null -ne $vals -and @($vals).Count -ge 2) { $v.Hist = @($vals) }
  return $v
}
function Format-OllamaView($snap) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "ollama"; $v.EngineId = $snap.Id
  $models = @($snap.Models)
  $count = $models.Count
  $subParts = @()
  if ($snap.Version) { $subParts += ("v" + $snap.Version) }
  if ($snap.EndpointDisplay) { $subParts += $snap.EndpointDisplay }
  $v.Sub = ($subParts -join " · ")
  $rows = @()
  $residencyUnknown = ($count -eq 0 -and $snap.PsKnown -eq $false)
  if ($count -gt 0) {
    $useTps = ([bool]$snap.SupportsTps -and ($snap.Active -or $null -ne $snap.MainTps))
    if ($snap.Active) {
      $v.Dot = "green"; $v.StateTone = "green"; $v.State = "generating"; $v.MainTone = "green"
    } else {
      $v.Dot = "blue"; $v.StateTone = "blue"
      if ($count -eq 1) { $v.State = "загружена" } else { $v.State = "загружено " + $count }
      $v.MainTone = "blue"
    }
    $totalVram = 0.0
    foreach ($m in $models) { if ($null -ne $m.Vram) { try { $totalVram += [double]$m.Vram } catch { } } }
    $first = $models[0]
    $meta = @($first.Family, $first.Params, $first.Quant) | Where-Object { $_ }
    $activeLabel = [string]$first.Name
    if ($snap.Active -and $count -gt 1) { $activeLabel = "активный runner · имя модели не сопоставлено" }
    if ($useTps) {
      $v.MainValue = FmtN $snap.MainTps "0.0"; $v.MainUnit = "tok/s"
      if ($snap.Live) {
        if ($null -ne $snap.MeanTps) { $v.Aux1 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux1 = "живая оценка" }
        $v.Aux2 = $activeLabel
      } else {
        if ($null -ne $snap.MainTps) { $v.Aux1 = "последний замер" } else { $v.Aux1 = "ожидание первого замера" }
        if ($null -ne $snap.MeanTps) { $v.Aux2 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux2 = $activeLabel }
      }
    } else {
      if ($totalVram -gt 0) { $v.MainValue = FmtN ([double]$totalVram / $script:GB) "0.0" } else { $v.MainValue = "—" }
      $v.MainUnit = "ГиБ VRAM"
      $v.Aux1 = [string]$first.Name
      $v.Aux2 = ($meta -join " · ")
    }
    if ($useTps) {
      $v.RightLabel = "PREFILL"; $v.RightTone = "blue"
      if ($snap.PrefillLive -and $null -ne $snap.PrefillTps -and [double]$snap.PrefillTps -gt 0) { $v.RightValue = (FmtRate $snap.PrefillTps) + " tok/s" } else { $v.RightValue = "—" }
    } else {
      $v.RightLabel = "МОДЕЛЕЙ"; $v.RightValue = [string]$count
    }
    if ($count -eq 1 -or $count -gt 1) {
      foreach ($m in $models) {
        $line = ""
        if ($useTps -or $count -gt 1) { $line = "• " + [string]$m.Name + " — " }
        if ($null -ne $m.Vram) { $line += "VRAM " + (FmtGiB $m.Vram) + " ГиБ" } else { $line += "VRAM —" }
        if ($null -ne $m.Context) { $line += " · контекст " + (FmtI $m.Context) + " ток." }
        $exp = Get-ExpiryLabel $m.Expires
        if ($exp) { $line += " · " + $exp }
        if ($count -eq 1) {
          $rows += New-Detail $line "blue"
        } else {
          $rows += New-Detail $line "text"
        }
      }
    }
  } elseif ($residencyUnknown) {
    $v.Dot = "amber"; $v.StateTone = "amber"; $v.State = "нет данных"; $v.MainTone = "amber"
    $v.MainValue = "—"; $v.MainUnit = "в памяти"; $v.Aux1 = "список моделей недоступен"; $v.Aux2 = "Ollama отвечает"
    $v.RightLabel = "МОДЕЛЕЙ"; $v.RightValue = "—"
    $rows += New-Detail "Ollama отвечает, но /api/ps не вернул список моделей — резидентность неизвестна." "amber"
  } else {
    $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "idle"; $v.MainTone = "blue"
    $v.MainValue = "0"; $v.MainUnit = "в памяти"; $v.Aux1 = "модель не загружена"; $v.Aux2 = "ожидание запроса"
    $v.RightLabel = "МОДЕЛЕЙ"; $v.RightValue = "0"
    $rows += New-Detail "Ollama отвечает, но модель сейчас не загружена." "text"
  }
  if ($snap.Active -and $count -gt 1) {
    $rows += New-Detail "Загружено несколько моделей: tok/s считается по активным слотам; API не сообщает, какая именно модель генерирует." "muted"
  }
  $rows += New-Rule
  if ($residencyUnknown) { $src = "источник: Ollama /api/version · /api/ps недоступен" }
  elseif ($snap.RunnerObserved) { $src = "источник: Ollama /api/ps + runner /slots" }
  else { $src = "источник: Ollama /api/ps" }
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  if ($residencyUnknown) {
    $rows += New-Detail "резидентность станет известна после ответа /api/ps" "muted"
  } elseif ($snap.RunnerObserved) {
    $rows += New-Detail "tok/s — оценка по /slots дочернего llama-server; prefill — по приросту processed; GPU API не отдаёт" "muted"
  } else {
    $rows += New-Detail "скорость tok/s и GPU: API Ollama их не отдаёт" "muted"
  }
  $v.Details = @($rows)
  return $v
}
function Get-FriendlyGpuName([string]$raw) {
  if (-not $raw) { return "" }
  $n = [regex]::Replace($raw, '(?i)^(cuda|hip|cpu):\d+\s*', '')
  $n = [regex]::Replace($n, '(?i)\s*:\s*cuda\w+\s*$', '')
  return $n.Trim()
}
function Format-ComfyView($snap) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "comfyui"; $v.EngineId = $snap.Id
  $subParts = @()
  if ($snap.Version) { $subParts += ("v" + $snap.Version) }
  if ($snap.EndpointDisplay) { $subParts += $snap.EndpointDisplay }
  $v.Sub = ($subParts -join " · ")
  $devices = @($snap.Devices)
  $gpuName = ""; $vramTotal = 0.0; $vramFree = 0.0
  foreach ($d in $devices) {
    if (-not $gpuName) { $gpuName = Get-FriendlyGpuName ([string]$d.Name) }
    if ($null -ne $d.VramTotal) { try { $vramTotal += [double]$d.VramTotal } catch { } }
    if ($null -ne $d.VramFree) { try { $vramFree += [double]$d.VramFree } catch { } }
  }
  $vramUsed = $vramTotal - $vramFree
  $v.MainTone = "blue"; $v.RightTone = "blue"
  if ($snap.QueueKnown) {
    if ($snap.Running -gt 0) { $v.Dot = "green"; $v.StateTone = "green"; $v.State = "выполняет " + $snap.Running; $v.MainTone = "green"; $v.RightTone = "green" }
    elseif ($snap.Pending -gt 0) { $v.Dot = "amber"; $v.StateTone = "amber"; $v.State = "в очереди " + $snap.Pending }
    else { $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "idle" }
    $v.MainValue = [string]$snap.Running; $v.MainUnit = "в работе"
    $v.RightLabel = "ОЖИДАЕТ"; $v.RightValue = [string]$snap.Pending
  } else {
    $v.Dot = "blue"; $v.StateTone = "blue"; $v.State = "отвечает"; $v.MainValue = "—"; $v.MainUnit = "очередь"
    $v.RightLabel = "ОЖИДАЕТ"; $v.RightValue = "—"
  }
  if ($gpuName) { $v.Aux1 = $gpuName } else { $v.Aux1 = "GPU не обнаружен" }
  if ($vramTotal -gt 0) { $v.Aux2 = "VRAM " + (FmtGiB $vramUsed) + " / " + (FmtGiB $vramTotal) + " ГиБ" } else { $v.Aux2 = "VRAM —" }
  $rows = @()
  if ($snap.QueueKnown) { $rows += New-Detail ("очередь: выполняется " + $snap.Running + " · ожидает " + $snap.Pending) "text" }
  else { $rows += New-Detail "очередь недоступна: /queue не ответил или вернул неожиданную форму" "amber" }
  $gpuLine = "GPU " + $v.Aux1
  if ($vramTotal -gt 0) { $gpuLine += " · VRAM " + (FmtGiB $vramUsed) + " / " + (FmtGiB $vramTotal) + " ГиБ" } else { $gpuLine += " · VRAM —" }
  $rows += New-Detail $gpuLine "blue"
  $hw = @()
  if ($null -ne $snap.RamTotal -and [double]$snap.RamTotal -gt 0 -and $null -ne $snap.RamFree) {
    $hw += "RAM " + (FmtGiB ([double]$snap.RamTotal - [double]$snap.RamFree)) + " / " + (FmtGiB $snap.RamTotal) + " ГиБ"
  } else { $hw += "RAM —" }
  if ($snap.Torch) { $hw += "PyTorch " + $snap.Torch }
  $rows += New-Detail ($hw -join " · ") "muted"
  if ($snap.Python -or $snap.Version) {
    $pr = @()
    if ($snap.Python) { $pr += "Python " + $snap.Python }
    if ($snap.Version) { $pr += "ComfyUI " + $snap.Version }
    $rows += New-Detail ($pr -join " · ") "dim"
  }
  $rows += New-Rule
  $src = "источник: ComfyUI /system_stats + /queue"
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $v.Details = @($rows)
  return $v
}
function Format-LlamaView($snap, $history) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "llamacpp"; $v.EngineId = $snap.Id
  $subParts = @()
  if ($snap.ModelName) { $subParts += [string]$snap.ModelName } else { $subParts += "модель —" }
  if ($snap.Quant) { $subParts += [string]$snap.Quant }
  if ($null -ne $snap.Ctx) { $subParts += "ctx " + (FmtCtx $snap.Ctx) }
  $v.Sub = ($subParts -join " · ")
  if ($snap.Active) { $v.Dot = "green"; $v.StateTone = "green"; $v.State = "generating" }
  else { $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "idle" }
  $v.MainTone = "green"; $v.MainValue = FmtN $snap.MainTps "0.0"; $v.MainUnit = "tok/s"
  if ($snap.Live) {
    if ($null -ne $snap.MeanTps) { $v.Aux1 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux1 = "живая оценка" }
    $v.Aux2 = ""
  } else {
    if ($null -ne $snap.MainTps) { $v.Aux1 = "последний замер" } else { $v.Aux1 = "ожидание запроса" }
    if ($null -ne $snap.MeanTps) { $v.Aux2 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux2 = "" }
  }
  $v.RightLabel = "PREFILL"; $v.RightTone = "blue"
  if ($snap.PrefillLive -and $null -ne $snap.PrefillTps -and [double]$snap.PrefillTps -gt 0) { $v.RightValue = (FmtRate $snap.PrefillTps) + " tok/s" } else { $v.RightValue = "—" }
  $rows = @()
  if ($snap.SlotsKnown) {
    $rows += New-Detail ("контекст " + (FmtI $snap.Ctx) + " ток. · слотов " + $snap.TotalSlots + " · занято " + $snap.BusyCount) "blue"
    if ($null -ne $snap.PromptTokens) {
      $p = "промпт " + (FmtI $snap.PromptTokens) + " ток."
      if ($null -ne $snap.PromptProcessed) { $p += " · обработано " + (FmtI $snap.PromptProcessed) }
      if ($null -ne $snap.PromptCache) { $p += " · кэш " + (FmtI $snap.PromptCache) }
      $rows += New-Detail $p "text"
    } else { $rows += New-Detail "промпт —" "text" }
    $rows += New-Detail ("сгенерировано " + (FmtI $snap.DecodeTotal) + " ток. · слотов в работе " + $snap.BusyCount) "text"
  } else {
    $rows += New-Detail ("контекст " + (FmtI $snap.Ctx) + " ток. · слотов " + [string]$snap.TotalSlots) "blue"
    $rows += New-Detail "слоты: /slots не ответил — прогресс недоступен" "amber"
  }
  $rows += New-Rule
  $src = "источник: llama.cpp /props + /slots"
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $rows += New-Detail "tok/s — оценка по приросту n_decoded между опросами" "muted"
  $rows += New-Detail "prefill — оценка по приросту n_prompt_tokens_processed" "muted"
  $v.Details = @($rows)
  if ($null -ne $history -and @($history).Count -ge 2) { $v.Hist = @($history) }
  return $v
}
function Format-LmStudioView($snap, $history) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "lmstudio"; $v.EngineId = $snap.Id
  $models = @($snap.Models)
  $hasStats = ($null -ne $snap.CompletedSeq -and [int]$snap.CompletedSeq -gt 0)
  $cliActive = [bool]$snap.Active
  $v.Sub = "LM Studio REST · " + $snap.EndpointDisplay
  if ($snap.CliObserved -or $hasStats) { $v.Sub += " · lms CLI" }
  $v.RightTone = "blue"; $v.MainTone = "blue"
  $rows = @()
  if ($snap.StateKnown) {
    $loaded = @($models | Where-Object { $_.State -ieq "loaded" })
    if ($loaded.Count -gt 0) {
      $first = $loaded[0]
      $meta = @($first.Arch, $first.Quant)
      if ($null -ne $first.LoadedCtx) { $meta += ("ctx " + (FmtCtx $first.LoadedCtx)) }
      if ($cliActive) {
        $v.Dot = "green"; $v.StateTone = "green"; $v.MainTone = "green"
        $rawStatus = ([string]$snap.CliStatus).ToLowerInvariant()
        if ($rawStatus -eq "generating") { $v.State = "generating" }
        elseif ($rawStatus -eq "processingprompt" -or $rawStatus -eq "processing_prompt") { $v.State = "читает промпт" }
        elseif ($rawStatus -eq "loading") { $v.State = "загружает модель" }
        elseif ($snap.CliStatus) { $v.State = [string]$snap.CliStatus }
        else { $v.State = "generating" }
      } else {
        $v.Dot = "blue"; $v.StateTone = "blue"; $v.MainTone = "blue"
        if ($loaded.Count -eq 1) { $v.State = "загружена" } else { $v.State = "загружено " + $loaded.Count }
      }
      if ($hasStats -or $cliActive) {
        $v.MainValue = FmtN $snap.CompletedTps "0.0"; $v.MainUnit = "tok/s"
        $tokLabel = "последний ответ"
        if ($cliActive) { $tokLabel = "прошлый ответ" }
        if ($null -ne $snap.CompletedTps) {
          $v.Aux1 = $tokLabel
          if ($null -ne $snap.CompletedPredictedTokens) { $v.Aux1 += " · " + (FmtI $snap.CompletedPredictedTokens) + " ток." }
        } elseif ($hasStats -and $null -ne $snap.CompletedPredictedTokens) {
          $v.Aux1 = $tokLabel + " · " + (FmtI $snap.CompletedPredictedTokens) + " ток. (tok/s не передан)"
        } elseif ($hasStats) {
          $v.Aux1 = $tokLabel + " · метрики не переданы"
        } elseif ($cliActive) { $v.Aux1 = "живой tok/s официальный API не отдаёт" }
        else { $v.Aux1 = "ожидание запроса" }
        if ($null -ne $snap.CompletedMeanTps) { $v.Aux2 = "среднее " + (FmtN $snap.CompletedMeanTps "0.0") + " tok/s" } else { $v.Aux2 = "" }
        $v.RightLabel = "TTFT"; $v.RightTone = "blue"
        if ($null -ne $snap.CompletedTtft) { $v.RightValue = (FmtN $snap.CompletedTtft "0.000") + " с" } else { $v.RightValue = "—" }
      } else {
        $v.MainValue = [string]$loaded.Count; $v.MainUnit = "в памяти"
        $v.Aux1 = [string]$first.Id
        $v.Aux2 = ((@($meta | Where-Object { $_ })) -join " · ")
        $v.RightLabel = "В КАТАЛОГЕ"; $v.RightValue = [string]$models.Count
      }
    } else {
      $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "idle"; $v.MainValue = "0"; $v.MainUnit = "в памяти"
      $v.Aux1 = "загруженная модель не выбрана"; $v.Aux2 = "LM Studio отвечает"
      $v.RightLabel = "В КАТАЛОГЕ"; $v.RightValue = [string]$models.Count
    }
    $shown = 0
    foreach ($m in $models) {
      if ($shown -ge 6) { break }
      $line = "• " + [string]$m.Id + " — " + [string]$m.State
      if ($null -ne $m.MaxCtx) { $line += " · ctx " + (FmtCtx $m.MaxCtx) }
      if ($m.Quant) { $line += " · " + $m.Quant }
      $rows += New-Detail $line "text"; $shown++
    }
    if ($models.Count -gt $shown) { $rows += New-Detail ("… ещё " + ($models.Count - $shown)) "muted" }
  } else {
    $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "отвечает"; $v.MainValue = [string]$models.Count; $v.MainUnit = "моделей в каталоге"
    $v.RightLabel = "ПОРТ"; $v.RightValue = if ($snap.Port -gt 0) { [string]$snap.Port } else { "—" }
    if ($models.Count -gt 0) { $v.Aux1 = [string]$models[0].Id } else { $v.Aux1 = "каталог моделей пуст" }
    $v.Aux2 = "состояние моделей API не сообщает"
    foreach ($m in $models) { $rows += New-Detail ("• " + [string]$m.Id) "text" }
  }
  if ($hasStats) {
    $lastPrefix = "последний ответ"
    if ($cliActive) { $lastPrefix = "прошлый ответ" }
    $parts = @()
    if ($null -ne $snap.CompletedTps) { $parts += (FmtN $snap.CompletedTps "0.0") + " tok/s" }
    if ($null -ne $snap.CompletedPredictedTokens) { $parts += (FmtI $snap.CompletedPredictedTokens) + " ток." }
    if ($null -ne $snap.CompletedTotalTime) { $parts += "за " + (FmtN $snap.CompletedTotalTime "0.00") + " с" }
    if ($parts.Count -gt 0) { $rows += New-Detail ($lastPrefix + ": " + ($parts -join " · ")) "text" }
    $tparts = @()
    if ($null -ne $snap.CompletedTtft) { $tparts += "TTFT " + (FmtN $snap.CompletedTtft "0.000") + " с" }
    if ($null -ne $snap.CompletedPromptTokens) { $tparts += "вход " + (FmtI $snap.CompletedPromptTokens) + " ток." }
    if ($null -ne $snap.CompletedTotalTokens) { $tparts += "всего " + (FmtI $snap.CompletedTotalTokens) + " ток." }
    if ($tparts.Count -gt 0) { $rows += New-Detail ($tparts -join " · ") "muted" }
    if ($parts.Count -eq 0 -and $tparts.Count -eq 0) { $rows += New-Detail ($lastPrefix + ": официальный CLI не передал числовые метрики") "muted" }
    if ($null -ne $snap.CompletedMeanTps) {
      $rows += New-Detail ("среднее по завершённым ответам: " + (FmtN $snap.CompletedMeanTps "0.0") + " tok/s") "muted"
    }
  }
  if ($snap.CliObserved) {
    $phase = [string]$snap.CliStatus
    if (-not $phase) { $phase = "—" }
    $phaseLine = "lms ps: " + $phase
    if ($null -ne $snap.CliQueued) { $phaseLine += " · очередь " + [int]$snap.CliQueued }
    $rows += New-Detail $phaseLine "muted"
    if ($cliActive) { $rows += New-Detail "живой tok/s официальный API LM Studio не отдаёт; показан прошлый завершённый замер" "dim" }
  }
  $rows += New-Rule
  $apiPath = "/api/v1/models"
  if ($snap.ApiVersion -eq "v0") { $apiPath = "/api/v0/models" }
  $src = "источник: LM Studio " + $apiPath
  if ($snap.CliObserved) { $src += " + lms ps --json" }
  if ($hasStats) { $src += " + lms log stream --stats --json" }
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $v.Details = @($rows)
  if ($null -ne $history -and @($history).Count -ge 2) { $v.Hist = @($history) }
  return $v
}
function Format-VllmView($snap, $history) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "openai"; $v.EngineId = $snap.Id
  $models = @($snap.Models)
  $subParts = @()
  if ($models.Count -gt 0 -and $models[0].Id) { $subParts += [string]$models[0].Id }
  if ($snap.Version) { $subParts += ("v" + $snap.Version) }
  if ($subParts.Count -eq 0) { $subParts += "OpenAI API" }
  $v.Sub = ($subParts -join " · ")
  if ($snap.Active) { $v.Dot = "green"; $v.StateTone = "green"; $v.State = "generating"; $v.MainTone = "green" }
  elseif ($null -ne $snap.VllmRunning) { $v.Dot = "blue"; $v.StateTone = "blue"; $v.State = "idle"; $v.MainTone = "blue" }
  else { $v.Dot = "amber"; $v.StateTone = "amber"; $v.State = "ограниченная телеметрия"; $v.MainTone = "blue" }
  $v.MainUnit = "tok/s"
  if ($snap.Live -and $null -ne $snap.MainTps) {
    $v.MainValue = FmtN $snap.MainTps "0.0"
    if ($null -ne $snap.MeanTps) { $v.Aux1 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux1 = "живая оценка" }
    $v.Aux2 = ""
  } else {
    $v.MainValue = "—"
    if ($snap.Active) { $v.Aux1 = "ожидание свежего замера" } else { $v.Aux1 = "ожидание запроса" }
    $v.Aux2 = ""
  }
  $v.RightLabel = "PREFILL"; $v.RightTone = "blue"
  if ($snap.PrefillLive -and $null -ne $snap.PrefillTps -and [double]$snap.PrefillTps -gt 0) { $v.RightValue = (FmtRate $snap.PrefillTps) + " tok/s" } else { $v.RightValue = "—" }
  $rows = @()
  if ($null -ne $snap.VllmRunning) {
    $q = "очередь: выполняется " + (FmtI $snap.VllmRunning)
    if ($null -ne $snap.VllmWaiting) { $q += " · ожидает " + (FmtI $snap.VllmWaiting) } else { $q += " · ожидает —" }
    $rows += New-Detail $q "text"
  } else { $rows += New-Detail "очередь: счётчик running отсутствует в /metrics" "amber" }
  if ($null -ne $snap.KvCachePerc) { $rows += New-Detail ("KV-кэш vLLM: " + (FmtN $snap.KvCachePerc "0.0") + "% занято") "blue" }
  else { $rows += New-Detail "KV-кэш vLLM: —" "muted" }
  $tokens = @()
  if ($null -ne $snap.DecodeTotal) { $tokens += "выдано " + (FmtI $snap.DecodeTotal) + " ток." }
  if ($null -ne $snap.PromptTokensTotal) { $tokens += "промпт " + (FmtI $snap.PromptTokensTotal) + " ток." }
  if ($null -ne $snap.PromptCachedTotal) { $tokens += "из кэша " + (FmtI $snap.PromptCachedTotal) + " ток." }
  if ($tokens.Count -gt 0) { $rows += New-Detail ("счётчики: " + ($tokens -join " · ")) "text" }
  if ($null -ne $snap.TtftWindowMeanSec) { $rows += New-Detail ("TTFT по histogram (первый токен в окне опроса): " + (FmtN $snap.TtftWindowMeanSec "0.000") + " с") "muted" }
  elseif ($null -ne $snap.TtftMeanSec) { $rows += New-Detail ("TTFT в среднем за всё время: " + (FmtN $snap.TtftMeanSec "0.000") + " с") "muted" }
  $rows += New-Rule
  $src = "источник: vLLM /metrics + /v1/models"
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $rows += New-Detail "tok/s и prefill — оценки по свежему приросту aggregate-счётчиков; пауза счётчика не ноль и не старая скорость; VRAM карты API не отдаёт" "muted"
  if ($snap.PromptIncludesCache) { $rows += New-Detail "prefill включает кэшированные токены: счётчик cached_total отсутствует" "dim" }
  $v.Details = @($rows)
  if ($snap.Active -and $null -ne $history -and @($history).Count -ge 2) { $v.Hist = @($history) }
  return $v
}
function Format-SglangView($snap, $history) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "openai"; $v.EngineId = $snap.Id
  $subParts = @()
  if ($snap.Model) { $subParts += [string]$snap.Model }
  elseif (@($snap.Models).Count -gt 0) { $subParts += [string]$snap.Models[0].Id }
  else { $subParts += "SGLang" }
  if ($snap.Version) { $subParts += ("v" + $snap.Version) }
  if ($snap.SglangAccelerator) { $subParts += [string]$snap.SglangAccelerator }
  $v.Sub = ($subParts -join " · ")
  $reportedFallback = $false
  if ($snap.Active) { $v.Dot = "green"; $v.StateTone = "green"; $v.State = "generating"; $v.MainTone = "green" }
  elseif ($null -ne $snap.SglangRunning) { $v.Dot = "blue"; $v.StateTone = "blue"; $v.State = "idle"; $v.MainTone = "blue" }
  else { $v.Dot = "amber"; $v.StateTone = "amber"; $v.State = "ограниченная телеметрия"; $v.MainTone = "blue" }
  $heroTps = $null
  if ($snap.Live -and $null -ne $snap.MainTps) { $heroTps = $snap.MainTps }
  elseif ([bool]$snap.Active -and $null -ne $snap.SglangReportedTps -and [double]$snap.SglangReportedTps -gt 0) { $heroTps = $snap.SglangReportedTps; $reportedFallback = $true }
  $v.MainValue = FmtN $heroTps "0.0"; $v.MainUnit = "tok/s"
  if ($reportedFallback) {
    $v.Aux1 = "gen_throughput движка"
    if ($null -ne $snap.DecodeTotal) { $v.Aux2 = "официальный gauge; история — по свежим приростам" } else { $v.Aux2 = "без истории до decode_moments[5]" }
  }
  elseif ($snap.Live) {
    if ($null -ne $snap.MeanTps) { $v.Aux1 = "среднее " + (FmtN $snap.MeanTps "0.0") } else { $v.Aux1 = "живая оценка" }
    $v.Aux2 = ""
  } else {
    if ([bool]$snap.Active) { $v.Aux1 = "ожидание свежего замера" } else { $v.Aux1 = "ожидание запроса" }
    $v.Aux2 = ""
  }
  $v.RightLabel = "PREFILL"; $v.RightTone = "blue"
  if ($snap.PrefillLive -and $null -ne $snap.PrefillTps -and [double]$snap.PrefillTps -gt 0) { $v.RightValue = (FmtRate $snap.PrefillTps) + " tok/s" } else { $v.RightValue = "—" }
  $rows = @()
  if ($null -ne $snap.SglangRunning) {
    $q = "очередь: выполняется " + (FmtI $snap.SglangRunning)
    if ($null -ne $snap.SglangWaiting) { $q += " · ожидает " + (FmtI $snap.SglangWaiting) } else { $q += " · ожидает —" }
    $rows += New-Detail $q "text"
  } else { $rows += New-Detail "очередь: /v1/loads не вернул num_running_reqs" "amber" }
  if ($null -ne $snap.KvCachePerc) {
    $kvLine = "KV-кэш SGLang: " + (FmtN $snap.KvCachePerc "0.0") + "%"
    if ($null -ne $snap.SglangTokensUsed -and $null -ne $snap.SglangTokensCapacity -and [double]$snap.SglangTokensCapacity -gt 0) {
      $kvLine += " · " + (FmtI $snap.SglangTokensUsed) + " / " + (FmtI $snap.SglangTokensCapacity) + " ток."
    }
    $rows += New-Detail $kvLine "blue"
  } else { $rows += New-Detail "KV-кэш SGLang: —" "muted" }
  if ($null -ne $snap.SglangMemoryWeightGB -or $null -ne $snap.SglangMemoryKvGB) {
    $mline = "память модели (по данным движка):"
    if ($null -ne $snap.SglangMemoryWeightGB) { $mline += " веса " + (FmtN $snap.SglangMemoryWeightGB "0.00") + " ГБ" }
    if ($null -ne $snap.SglangMemoryKvGB) { $mline += " · KV-пул " + (FmtN $snap.SglangMemoryKvGB "0.00") + " ГБ" }
    $rows += New-Detail $mline "muted"
  }
  if ($null -ne $snap.SglangCacheHitPerc) { $rows += New-Detail ("попаданий в кэш (макс. по DP): " + (FmtN $snap.SglangCacheHitPerc "0.0") + "%") "muted" }
  $counters = @()
  if ($null -ne $snap.DecodeTotal) { $counters += "декодировано " + (FmtI $snap.DecodeTotal) + " ток." }
  if ($null -ne $snap.PromptProcessed) { $counters += "prefill без кэша " + (FmtI $snap.PromptProcessed) + " ток." }
  if ($counters.Count -gt 0) { $rows += New-Detail ("накопительно: " + ($counters -join " · ")) "text" }
  $rows += New-Rule
  $src = "источник: SGLang /v1/loads?include=all + /v1/models"
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $rows += New-Detail "tok/s и prefill — средние по свежему приросту cumulative-счётчиков между публикациями /v1/loads; пауза счётчика не ноль и не старая скорость; KV-память — по данным движка" "muted"
  $v.Details = @($rows)
  if ($snap.Active -and $null -ne $history -and @($history).Count -ge 2) { $v.Hist = @($history) }
  return $v
}
function Format-OpenAiView($snap, $history = $null) {
  if ($snap.EngineFlavor -eq "vllm") { return Format-VllmView $snap $history }
  if ($snap.EngineFlavor -eq "sglang") { return Format-SglangView $snap $history }
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "openai"; $v.EngineId = $snap.Id
  $models = @($snap.Models)
  $v.Sub = "OpenAI-совместимый API · " + $snap.EndpointDisplay
  $v.Dot = "blue"; $v.StateTone = "blue"; $v.State = "отвечает"; $v.MainTone = "blue"; $v.RightTone = "blue"
  $v.MainValue = [string]$models.Count; $v.MainUnit = "моделей в API"
  $v.RightLabel = "ПОРТ"
  if ($snap.Port -gt 0) { $v.RightValue = [string]$snap.Port } else { $v.RightValue = "—" }
  if ($models.Count -gt 0) { $v.Aux1 = [string]$models[0].Id } else { $v.Aux1 = "список моделей пуст" }
  if ($models.Count -gt 1) { $v.Aux2 = "и ещё " + ($models.Count - 1) } else { $v.Aux2 = "" }
  $rows = @()
  $shown = 0
  foreach ($m in $models) {
    if ($shown -ge 6) { break }
    $line = "• " + [string]$m.Id
    if ($null -ne $m.Ctx) { $line += " · ctx " + (FmtCtx $m.Ctx) }
    $rows += New-Detail $line "text"; $shown++
  }
  if ($models.Count -gt $shown) { $rows += New-Detail ("… ещё " + ($models.Count - $shown)) "muted" }
  if ($shown -eq 0) { $rows += New-Detail "Сервер отвечает, но не перечислил ни одной модели." "muted" }
  if ($snap.TelemetryWarning) { $rows += New-Detail ([string]$snap.TelemetryWarning) "amber" }
  $rows += New-Rule
  $src = "источник: " + $snap.Name + " /v1/models"
  if ($snap.Pid -gt 0) { $src += " · PID " + $snap.Pid }
  if ($snap.EndpointDisplay) { $src += " · " + $snap.EndpointDisplay }
  $rows += New-Detail $src "dim"
  $rows += New-Detail "скорость, очередь и VRAM через этот API не передаются" "muted"
  $v.Details = @($rows)
  return $v
}
function Format-ProcessView($snap) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = "process"; $v.EngineId = $snap.Id
  $v.Sub = [string]$snap.ExeName + " · PID " + $snap.Pid
  if ($snap.Url) { $v.Sub += " · " + $snap.EndpointDisplay }
  $v.Dot = "amber"; $v.StateTone = "amber"; $v.State = "процесс запущен"; $v.MainTone = "amber"; $v.RightTone = "blue"
  $v.MainValue = FmtGiB $snap.WorkingSetBytes; $v.MainUnit = "ГиБ RAM процесса"
  if ($snap.ModelHint) { $v.Aux1 = "модель " + $snap.ModelHint } else { $v.Aux1 = "локальный процесс движка" }
  if ($snap.Port -gt 0) { $v.Aux2 = "порт " + $snap.Port } else { $v.Aux2 = "без HTTP-порта" }
  $v.RightLabel = "PID"; $v.RightValue = [string]$snap.Pid
  $rows = @()
  if ($snap.ModelHint) { $rows += New-Detail ("модель: " + $snap.ModelHint) "text" }
  $rows += New-Detail "API не распознан — телеметрия ограничена" "amber"
  $rows += New-Detail ("процесс " + [string]$snap.ExeName + " · PID " + $snap.Pid) "text"
  if ($snap.Port -gt 0) { $rows += New-Detail ("порт: " + $snap.Port + " · " + $snap.EndpointDisplay) "blue" } else { $rows += New-Detail "сетевой порт не найден" "muted" }
  $rows += New-Rule
  $rows += New-Detail "источник: список процессов Windows (только чтение)" "dim"
  $v.Details = @($rows)
  return $v
}
function Format-OfflineView($snap) {
  $v = New-View
  $v.Name = $snap.Name; $v.Kind = $snap.Kind; $v.EngineId = $snap.Id; $v.Online = $false
  $v.Dot = "red"; $v.StateTone = "red"; $v.State = "нет связи"
  $v.Sub = [string]$snap.EndpointDisplay + " · сервер не отвечает"
  $v.MainValue = "—"; $v.MainUnit = if ($snap.Kind -eq "polystrata") { "tok/s" } else { "" }; $v.MainTone = "slate"
  $v.Aux1 = ""; $v.Aux2 = ""; $v.RightLabel = ""; $v.RightValue = "—"
  $v.Details = @((New-Detail "Монитор продолжает опрос и вернётся к данным, когда сервер поднимется." "muted"))
  return $v
}
function Format-NoEnginesView {
  $v = New-View
  $v.Name = "Движки"; $v.Dot = "slate"; $v.StateTone = "slate"; $v.State = "не найдено"
  $v.Sub = "локальные ИИ-движки не обнаружены"; $v.MainValue = "0"; $v.MainUnit = "движков"; $v.MainTone = "blue"
  $v.RightLabel = "АВТОПОИСК"; $v.RightValue = if ($script:DiscoveryEnabled) { [string][int]($script:DiscoveryMs / 1000) + " с" } else { "выкл." }
  $v.Details = @(
    (New-Detail "Запустите движок — монитор подхватит его автоматически." "text"),
    (New-Detail "Проверяются loopback-порты, известные процессы и API-сигнатуры." "muted"),
    (New-Rule),
    (New-Detail "Монитор ничего не запускает, не останавливает и не меняет в движках." "dim")
  )
  return $v
}
function Format-View($snap, [int]$index, [int]$count, [bool]$pinned, $history = $null) {
  if ($null -eq $snap) { $v = Format-NoEnginesView }
  elseif (-not $snap.Online) { $v = Format-OfflineView $snap }
  else {
    switch ([string]$snap.Kind) {
      "polystrata" { $v = Format-PolyView $snap $history }
      "ollama" { $v = Format-OllamaView $snap }
      "comfyui" { $v = Format-ComfyView $snap }
      "llamacpp" { $v = Format-LlamaView $snap $history }
      "lmstudio" { $v = Format-LmStudioView $snap $history }
      "openai" { $v = Format-OpenAiView $snap $history }
      "process" { $v = Format-ProcessView $snap }
      default { $v = Format-OfflineView $snap }
    }
  }
  if ($count -gt 1) {
    $v.Count = $count; $v.Position = [string]$index + "/" + [string]$count; $v.Pinned = $pinned
  } else {
    $v.Count = $count; $v.Position = ""; $v.Pinned = $false
  }
  return $v
}


# ---- live monitor state (discovery cache, polling, histories) ---------------
$script:ManualId = ""
$script:LastActive = @{}
$script:Histories = @{}
$script:LlamaStates = @{}
$script:LmHistorySeq = @{}
$script:DescriptorCache = @()
$script:DiscoveryDone = $false
$script:DiscoveryNextAt = 0.0
$script:LastState = $null
$script:PollShared = $null
$script:PollPS = $null
$script:PollRunspace = $null
$script:PollAsync = $null
$script:LmLogPS = $null
$script:LmLogRunspace = $null
$script:LmLogAsync = $null
$script:LmStatsShared = $null
function Get-MonitorDescriptors([switch]$Force) {
  $now = Get-NowSec
  if (-not $Force -and $script:DiscoveryDone -and $now -lt $script:DiscoveryNextAt) { return @($script:DescriptorCache) }
  $found = @(Find-EngineDescriptors)
  $script:DescriptorCache = @($found)
  $script:DiscoveryDone = $true
  $script:DiscoveryNextAt = $now + ($script:DiscoveryMs / 1000.0)
  return @($found)
}
# Network/process I/O only. Safe to execute in a background runspace.
function Get-PolledSnaps {
  $now = Get-NowSec
  $descs = @(Get-MonitorDescriptors)
  $snaps = @()
  foreach ($d in $descs) { $snaps += Get-EngineSnapshot $d }
  return @{ Snaps = @($snaps); Now = $now }
}
# Pure-ish UI-state work: llama/Ollama deltas, history, auto selection. Runs on the UI thread.
function Resolve-MonitorState($rawSnaps, [double]$now) {
  $snaps = @()
  foreach ($rawSnap in @($rawSnaps)) {
    $snap = $rawSnap
    if ($snap.Kind -eq "llamacpp" -or $snap.Kind -eq "ollama" -or ($snap.Kind -eq "openai" -and $snap.SupportsTps)) {
      $prevRate = $null
      if ($script:LlamaStates.ContainsKey($snap.Id)) { $prevRate = $script:LlamaStates[$snap.Id] }
      $newRate = Update-LlamaRate $snap $prevRate $now
      $script:LlamaStates[$snap.Id] = $newRate
    }
    if ($snap.Online -and $snap.Active) { $script:LastActive[$snap.Id] = $now }
    $append = $false
    $appendVal = 0.0
    if ($snap.Online -and $snap.SupportsTps -and $null -ne $snap.MainTps) {
      if ($snap.Kind -eq "llamacpp" -or $snap.Kind -eq "ollama" -or ($snap.Kind -eq "openai" -and $snap.SupportsTps)) { $append = ($snap.Active -and $snap.Live -and $null -ne $snap.LiveTps) }
      elseif ($snap.Kind -eq "polystrata") { $append = ($snap.Active -and $snap.IsGen) }
      if ($append) { $appendVal = [double]$snap.MainTps; if ($snap.Kind -eq "llamacpp" -or $snap.Kind -eq "ollama" -or ($snap.Kind -eq "openai" -and $snap.SupportsTps)) { $appendVal = [double]$snap.LiveTps } }
    }
    if ($snap.Kind -eq "lmstudio" -and $null -ne $snap.CompletedSeq -and [int]$snap.CompletedSeq -gt 0) {
      $prevSeq = 0
      if ($script:LmHistorySeq.ContainsKey($snap.Id)) { $prevSeq = [int]$script:LmHistorySeq[$snap.Id] }
      if ([int]$snap.CompletedSeq -ne $prevSeq) {
        $script:LmHistorySeq[$snap.Id] = [int]$snap.CompletedSeq
        if ($null -ne $snap.CompletedTps) {
          $append = $true; $appendVal = [double]$snap.CompletedTps
        }
      }
    }
    if ($append) {
      if (-not $script:Histories.ContainsKey($snap.Id)) { $script:Histories[$snap.Id] = New-Object 'System.Collections.Generic.List[double]' }
      $lst = $script:Histories[$snap.Id]
      try {
        $lst.Add([double]$appendVal)
        while ($lst.Count -gt 60) { $lst.RemoveAt(0) }
      } catch { }
    }
    $snaps += $snap
  }
  # Drop tracking state for engines that disappeared from discovery.
  $present = @{}
  foreach ($s in $snaps) { $present[[string]$s.Id] = $true }
  foreach ($map in @($script:LastActive, $script:LlamaStates, $script:Histories, $script:LmHistorySeq)) {
    foreach ($k in @($map.Keys)) { if (-not $present.ContainsKey([string]$k)) { $map.Remove($k) } }
  }
  $online = @($snaps | Where-Object { $_.Online } | Sort-Object @{ Expression = { Get-EngineSortKey $_ }; Descending = $false }, Id)
  if ($script:ManualId) {
    $still = $false
    foreach ($s in $online) { if ($s.Id -eq $script:ManualId) { $still = $true; break } }
    if (-not $still) { $script:ManualId = "" }
  }
  $selectedId = Select-EngineId $snaps $script:ManualId $script:LastActive $now
  $selected = $null; $index = 0
  for ($i = 0; $i -lt $online.Count; $i++) {
    if ($online[$i].Id -eq $selectedId) { $selected = $online[$i]; $index = $i + 1; break }
  }
  if ($null -eq $selected -and $online.Count -eq 0 -and $snaps.Count -gt 0) {
    # Configured but unreachable endpoint: keep a useful red "нет связи" placeholder.
    $selected = @($snaps | Sort-Object @{ Expression = { Get-EngineSortKey $_ }; Descending = $false })[0]
  }
  $history = $null
  if ($selected -and $script:Histories.ContainsKey($selected.Id)) { $history = $script:Histories[$selected.Id] }
  $view = Format-View $selected $index $online.Count ([bool]$script:ManualId) $history
  $state = @{ Snaps = @($snaps); Online = @($online); Selected = $selected; View = $view; SelectedId = $selectedId; Now = $now }
  $script:LastState = $state
  return $state
}
function Get-MonitorState {
  $batch = Get-PolledSnaps
  return Resolve-MonitorState $batch.Snaps $batch.Now
}
# One background runspace performs all blocking network/process work. The WPF
# thread only checks Shared.Version and renders the newest immutable batch.
function Initialize-PollWorker {
  $shared = [hashtable]::Synchronized(@{
    Version = 0; Batch = $null; Error = ""; Stop = $false
    LmSeq = 0; LmLastTps = $null; LmTpsSum = 0.0; LmTpsCount = 0; LmStatsCount = 0
    LmTtftSec = $null; LmPromptTokens = $null; LmPredictedTokens = $null; LmTotalTokens = $null; LmTotalTimeSec = $null
    LmStopReason = ""; LmLogError = ""; LmLogPid = $null; LmServerOnline = $false; LmLogReconnects = 0
  })
  $rs = [runspacefactory]::CreateRunspace()
  $rs.ApartmentState = [System.Threading.ApartmentState]::MTA
  $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
  $rs.Open()
  $ps = [powershell]::Create()
  $ps.Runspace = $rs
  $extraArr = [string[]]@($script:ExtraUrls | ForEach-Object { [string]$_ })
  $lmsPath = Resolve-LmsCliPath
  $wa = @{
    ScriptPath = $script:SelfPath; BaseUrl = $script:BaseUrl; ConfigPath = $script:ConfigPath; ApiKeyEnv = $script:ApiKeyEnv
    IntervalMs = $script:IntervalMs; DiscoveryMs = $script:DiscoveryMs; DiscoveryEnabled = $script:DiscoveryEnabled; ExtraUrls = $extraArr
    LmsPath = $lmsPath
  }
  $rs.SessionStateProxy.SetVariable("Shared", $shared)
  $rs.SessionStateProxy.SetVariable("WorkerArgs", $wa)
  $worker = @'
$ErrorActionPreference = "Stop"
$wa = $WorkerArgs
$oldLib = $env:OVERLAY_LIBRARY_ONLY
$env:OVERLAY_LIBRARY_ONLY = "1"
try { . $wa.ScriptPath } finally {
  if ($null -eq $oldLib) { Remove-Item Env:OVERLAY_LIBRARY_ONLY -ErrorAction SilentlyContinue } else { $env:OVERLAY_LIBRARY_ONLY = $oldLib }
}
$script:BaseUrl = [string]$wa.BaseUrl
$script:ConfigPath = [string]$wa.ConfigPath
$script:ApiKeyEnv = [string]$wa.ApiKeyEnv
$script:ApiKey = ""
$script:IntervalMs = [int]$wa.IntervalMs
$script:DiscoveryMs = [int]$wa.DiscoveryMs
$script:DiscoveryEnabled = [bool]$wa.DiscoveryEnabled
$script:ExtraUrls = New-Object System.Collections.Generic.List[string]
foreach ($u in @($wa.ExtraUrls)) { if ($u) { $script:ExtraUrls.Add([string]$u) } }
$script:LmsCliCandidate = [string]$wa.LmsPath
$script:LmCliResolved = ""
$script:LmCliResolvedSet = $false
$script:LmStatsShared = $Shared
while (-not [bool]$Shared.Stop) {
  try {
    $batch = Get-PolledSnaps
    $Shared.Batch = $batch
    $Shared.Error = ""
    $Shared.Version = [int]$Shared.Version + 1
  } catch {
    $Shared.Error = $_.Exception.Message
  }
  $sleepMs = [Math]::Max(250, [int]$wa.IntervalMs)
  $slept = 0
  while ($slept -lt $sleepMs -and -not [bool]$Shared.Stop) {
    $step = [Math]::Min(100, $sleepMs - $slept)
    Start-Sleep -Milliseconds $step
    $slept += $step
  }
}
'@
  [void]$ps.AddScript($worker)
  $async = $ps.BeginInvoke()
  $script:PollShared = $shared; $script:PollPS = $ps; $script:PollRunspace = $rs; $script:PollAsync = $async
  if ($lmsPath) {
    try { Start-LmsLogWorker $shared $lmsPath } catch { $shared.LmLogError = $_.Exception.Message }
  }
}
function Start-LmsLogWorker($shared, [string]$lmsPath) {
  $lrs = [runspacefactory]::CreateRunspace()
  $lrs.ApartmentState = [System.Threading.ApartmentState]::MTA
  $lrs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
  $lrs.Open()
  $lps = [powershell]::Create()
  $lps.Runspace = $lrs
  $lrs.SessionStateProxy.SetVariable("Shared", $shared)
  $lrs.SessionStateProxy.SetVariable("LmsPath", $lmsPath)
  $lrs.SessionStateProxy.SetVariable("ParserDefinition", ${function:Update-LmLogState}.ToString())
  $logScript = @'
$ErrorActionPreference = "Stop"
$null = New-Item -Path function:Update-LmLogState -Value ([scriptblock]::Create($ParserDefinition)) -Force
while (-not [bool]$Shared.Stop) {
  # Start immediately so the subscription is ready before the first request.
  # If LM Studio is unavailable or restarts, the CLI exits and we retry after one second.
  $proc = $null
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $LmsPath
    $psi.Arguments = "log stream --source model --filter output --stats --json"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = Split-Path -Parent $LmsPath
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    if ($proc.Start()) {
      $Shared.LmLogPid = $proc.Id
      # Drain stderr asynchronously so its pipe cannot fill. Its text is never displayed or saved.
      $errTask = $proc.StandardError.ReadToEndAsync()
      while (-not [bool]$Shared.Stop) {
        $line = $proc.StandardOutput.ReadLine()
        if ($null -eq $line) { break }
        if (-not $line.Trim()) { continue }
        Update-LmLogState $Shared $line
      }
    } else {
      $Shared.LmLogError = "lms log stream did not start"
    }
  } catch {
    $Shared.LmLogError = $_.Exception.Message
  } finally {
    if ($proc) { try { if (-not $proc.HasExited) { $proc.Kill() }; $proc.Dispose() } catch { } }
    $Shared.LmLogPid = $null
  }
  if (-not [bool]$Shared.Stop) {
    $Shared.LmLogReconnects = [int]$Shared.LmLogReconnects + 1
    $paused = 0
    while ($paused -lt 1000 -and -not [bool]$Shared.Stop) {
      Start-Sleep -Milliseconds 100
      $paused += 100
    }
  }
}
'@
  [void]$lps.AddScript($logScript)
  $lasync = $lps.BeginInvoke()
  $script:LmLogPS = $lps; $script:LmLogRunspace = $lrs; $script:LmLogAsync = $lasync
}
function Stop-PollWorker {
  try { if ($script:PollShared) { $script:PollShared.Stop = $true } } catch { }
  try {
    if ($script:PollShared -and $script:PollShared.LmLogPid) {
      Stop-Process -Id ([int]$script:PollShared.LmLogPid) -Force -ErrorAction SilentlyContinue
    }
  } catch { }
  try { if ($script:LmLogPS -and $script:LmLogAsync) { [void]$script:LmLogPS.BeginStop($null, $null) } } catch { }
  try { if ($script:PollPS -and $script:PollAsync) { [void]$script:PollPS.BeginStop($null, $null) } } catch { }
}
function Format-SnapshotText($state) {
  $v = $state.View
  $lines = @()
  $lines += "Engine = " + $v.Name
  $lines += "EngineId = " + $v.EngineId
  $lines += "Kind = " + $v.Kind
  $lines += "Online = " + $v.Online
  $lines += "State = " + $v.State
  $lines += "Sub = " + $v.Sub
  $lines += "Speed = " + $v.MainValue
  $lines += "MainUnit = " + $v.MainUnit
  $lines += "RightLabel = " + $v.RightLabel
  $lines += "RightValue = " + $v.RightValue
  if ($v.Kind -eq "polystrata") { $lines += "Pre = " + $v.RightValue }
  $lines += "Aux1 = " + $v.Aux1
  $lines += "Aux2 = " + $v.Aux2
  $lines += "Position = " + $v.Position
  $lines += "Pinned = " + $v.Pinned
  $lines += "Engines = " + $state.Online.Count
  $idx = 0
  foreach ($d in @($v.Details)) {
    if ($d.Rule) { $lines += "Rule = ---" } else { $idx++; $lines += ("Line" + $idx + " = " + $d.Text) }
  }
  $hc = 0
  if ($null -ne $v.Hist) { $hc = @($v.Hist).Count }
  $lines += "HistoryCount = " + $hc
  return ($lines -join [Environment]::NewLine)
}
function Format-ListText($state) {
  $out = @()
  foreach ($s in @($state.Snaps)) {
    $name = ""; if ($s.Name) { $name = $s.Name }
    $model = ""; if ($s.ModelName) { $model = $s.ModelName } elseif ($s.Model) { $model = $s.Model }
    $out += ("kind={0} name=`"{1}`" online={2} active={3} loaded={4} port={5} pid={6} model=`"{7}`" id={8}" -f $s.Kind, $name, $s.Online, $s.Active, $s.Loaded, $s.Port, $s.Pid, $model, $s.Id)
  }
  $out += ("COUNT={0}" -f $state.Online.Count)
  return ($out -join [Environment]::NewLine)
}
function Get-RequestedView($state) {
  if (-not $script:RequestedEngine) { return $state.View }
  $id = Find-EngineByRequest $script:RequestedEngine $state.Online
  if (-not $id) { return $null }
  $online = $state.Online
  for ($i = 0; $i -lt $online.Count; $i++) {
    if ($online[$i].Id -eq $id) {
      $h = $null
      if ($script:Histories.ContainsKey($id)) { $h = $script:Histories[$id] }
      return (Format-View $online[$i] ($i + 1) $online.Count $false $h)
    }
  }
  return $null
}

# ---- explicit local engine control (only user-initiated stop) ----------------
function Get-StopNormalizedName([string]$name) {
  if (-not $name) { return "" }
  return [System.IO.Path]::GetFileNameWithoutExtension($name.Trim()).ToLowerInvariant()
}
function Get-ProcessTreeNodes([int]$rootPid, $processes) {
  $byParent = @{}
  foreach ($p in @($processes)) {
    if ($null -eq $p) { continue }
    $parent = [int]$p.ParentProcessId
    if (-not $byParent.ContainsKey($parent)) { $byParent[$parent] = New-Object System.Collections.ArrayList }
    [void]$byParent[$parent].Add($p)
  }
  $root = $null
  foreach ($p in @($processes)) { if ([int]$p.ProcessId -eq $rootPid) { $root = $p; break } }
  if ($null -eq $root) { return @() }
  $nodes = New-Object System.Collections.ArrayList
  $pending = @(@{ Proc = $root; Depth = 0 }); $seen = @{ $rootPid = $true }
  for ($i = 0; $i -lt $pending.Count; $i++) {
    $item = $pending[$i]; [void]$nodes.Add($item)
    $children = $null
    if ($byParent.ContainsKey([int]$item.Proc.ProcessId)) { $children = $byParent[[int]$item.Proc.ProcessId] }
    if ($null -eq $children) { continue }
    foreach ($child in @($children)) {
      $cid = [int]$child.ProcessId
      if ($cid -le 0 -or $seen.ContainsKey($cid)) { continue }
      $seen[$cid] = $true
      $pending += @{ Proc = $child; Depth = ([int]$item.Depth + 1) }
    }
  }
  return @($nodes.ToArray() | Sort-Object @{ Expression = { [int]$_.Depth }; Descending = $true })
}
function Stop-VerifiedProcessTree([int]$RootPid, [string[]]$AllowedNames, [string]$ExpectedCreation = "", $Processes = $null, [int[]]$ProtectedPids = @()) {
  # Caller must first identify the engine through its API. This second gate rejects a
  # stale/recycled PID or an unexpected executable name before terminating anything.
  $out = @{ Success = $false; AlreadyStopped = $false; StoppedPids = @(); Errors = @(); Reason = "" }
  if ($RootPid -le 0) { $out.Reason = "invalid-pid"; return $out }
  if ($null -eq $Processes) { $Processes = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue) }
  $root = $null
  foreach ($p in @($Processes)) { if ([int]$p.ProcessId -eq $RootPid) { $root = $p; break } }
  if ($null -eq $root) { $out.Success = $true; $out.AlreadyStopped = $true; $out.Reason = "already-gone"; return $out }
  $rootName = Get-StopNormalizedName ([string]$root.Name)
  $allowed = @($AllowedNames | ForEach-Object { Get-StopNormalizedName ([string]$_) } | Where-Object { $_ })
  if ($allowed -notcontains $rootName) { $out.Reason = "identity-mismatch"; return $out }
  if ($ExpectedCreation -and [string]$root.CreationDate -ne $ExpectedCreation) { $out.Reason = "creation-mismatch"; return $out }
  $protected = @($PID) + @($ProtectedPids | Where-Object { $_ -gt 0 })
  if ($protected -contains $RootPid) { $out.Reason = "protected-pid"; return $out }
  $nodes = @(Get-ProcessTreeNodes $RootPid $Processes)
  foreach ($node in $nodes) {
    $proc = $node.Proc; $targetPid = [int]$proc.ProcessId
    if ($protected -contains $targetPid) { $out.Errors += ("refused protected pid " + $targetPid); continue }
    try {
      $live = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
      if ($null -ne $live) { Stop-Process -Id $targetPid -Force -ErrorAction Stop; $out.StoppedPids += $targetPid }
    } catch {
      if (Get-Process -Id $targetPid -ErrorAction SilentlyContinue) { $out.Errors += ("pid " + $targetPid + ": " + $_.Exception.Message) }
    }
  }
  $wait = [Diagnostics.Stopwatch]::StartNew()
  while ($wait.ElapsedMilliseconds -lt 1800 -and $null -ne (Get-Process -Id $RootPid -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 80 }
  $alive = ($null -ne (Get-Process -Id $RootPid -ErrorAction SilentlyContinue))
  $out.Success = (-not $alive)
  if ($alive) { $out.Reason = "still-running" } elseif ($out.Reason -eq "") { $out.Reason = "stopped" }
  return $out
}
function Invoke-CaptureProcess([string]$Exe, [string]$Arguments, [int]$TimeoutMs = 5000) {
  $proc = $null
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe; $psi.Arguments = $Arguments; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $proc = New-Object System.Diagnostics.Process; $proc.StartInfo = $psi
    if (-not $proc.Start()) { return @{ Ok = $false; ExitCode = -1; StdOut = ""; StdErr = "start failed"; TimedOut = $false } }
    $outTask = $proc.StandardOutput.ReadToEndAsync(); $errTask = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit($TimeoutMs)) { try { $proc.Kill() } catch { }; return @{ Ok = $false; ExitCode = -1; StdOut = ""; StdErr = "timeout"; TimedOut = $true } }
    return @{ Ok = ($proc.ExitCode -eq 0); ExitCode = $proc.ExitCode; StdOut = [string]$outTask.Result; StdErr = [string]$errTask.Result; TimedOut = $false }
  } catch {
    return @{ Ok = $false; ExitCode = -1; StdOut = ""; StdErr = $_.Exception.Message; TimedOut = $false }
  } finally { if ($proc) { try { $proc.Dispose() } catch { } } }
}
function Get-DockerStopContainers([int]$Port, [int]$TimeoutMs = 4500) {
  $cmd = Get-Command "docker.exe" -ErrorAction SilentlyContinue
  if (-not $cmd) { return @{ Ok = $false; Containers = @(); Error = "docker CLI unavailable" } }
  $fmt = 'ps --filter "publish=' + $Port + '" --format "{{.ID}}|{{.Names}}|{{.Image}}|{{.Ports}}"'
  $r = Invoke-CaptureProcess ([string]$cmd.Source) $fmt $TimeoutMs
  if (-not $r.Ok) { return @{ Ok = $false; Containers = @(); Error = ([string]$r.StdErr).Trim() } }
  $items = @()
  foreach ($line in ([string]$r.StdOut -split "`r?`n")) {
    if (-not $line.Trim()) { continue }
    $parts = $line -split '\|', 4
    if ($parts.Count -lt 4 -or $parts[0] -notmatch '^[0-9a-fA-F]{6,64}$') { continue }
    $map = [regex]::Escape([string]$Port)
    if ($parts[3] -notmatch ('(?:^|,\s*)[^,\s]*:' + $map + '->')) { continue }
    $items += @{ Id = [string]$parts[0]; Name = [string]$parts[1]; Image = [string]$parts[2]; Ports = [string]$parts[3] }
  }
  return @{ Ok = $true; Containers = @($items); Error = "" }
}
function Get-ProcessStopRoot($rootPid, $processes, [string[]]$FamilyNames) {
  $family = @($FamilyNames | ForEach-Object { Get-StopNormalizedName ([string]$_) })
  $byPid = @{}; foreach ($p in @($processes)) { $byPid[[int]$p.ProcessId] = $p }
  $curPid = [int]$rootPid; $cur = $null
  if ($byPid.ContainsKey($curPid)) { $cur = $byPid[$curPid] }
  for ($depth = 0; $depth -lt 8 -and $null -ne $cur; $depth++) {
    $ppid = [int]$cur.ParentProcessId
    if ($ppid -le 0 -or -not $byPid.ContainsKey($ppid)) { break }
    $parent = $byPid[$ppid]
    if ($family -notcontains (Get-StopNormalizedName ([string]$parent.Name))) { break }
    $cur = $parent; $curPid = [int]$cur.ProcessId
  }
  return @{ Proc = $cur; Pid = $curPid }
}
function Get-EngineStopPlan($snaps, $processes = $null) {
  if ($null -eq $processes) { $processes = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue) }
  $byPid = @{}; foreach ($p in @($processes)) { $byPid[[int]$p.ProcessId] = $p }
  $entries = @(); $skipped = @()
  foreach ($snap in @($snaps)) {
    if ($null -eq $snap -or -not [bool]$snap.Online -or [string]$snap.Kind -eq "process") { continue }
    $label = [string]$snap.Name
    if ([int]$snap.Pid -le 0) { $skipped += @{ Label = $label; Port = [int]$snap.Port; Reason = "pid-unavailable" }; continue }
    $rootPid = [int]$snap.Pid
    if (-not $byPid.ContainsKey($rootPid)) { $skipped += @{ Label = $label; Port = [int]$snap.Port; Reason = "process-not-found" }; continue }
    $root = $byPid[$rootPid]; $cls = Get-ProcessClassification $root; $nameNorm = Get-StopNormalizedName ([string]$root.Name)
    $kind = [string]$snap.Kind; $method = ""; $entryPid = $rootPid; $allowed = @($nameNorm); $entryRoot = $root
    switch ($kind) {
      "ollama" {
        if ($cls -and $cls.Hint -eq "ollama") {
          $top = Get-ProcessStopRoot $rootPid $processes @("ollama", "ollama app")
          if ($null -ne $top.Proc) { $entryRoot = $top.Proc; $entryPid = [int]$top.Pid }
          $allowed = @("ollama", "ollama app"); $method = "ollama-unload-tree"
        }
      }
      "llamacpp" { if ($cls -and $cls.Hint -eq "llamacpp" -and -not $cls.ProcessOnly) { $method = "stop-tree" } }
      "polystrata" { if ($cls -and ($cls.Hint -eq "polystrata" -or $cls.Hint -eq "strata-engine")) { $method = "stop-tree" } }
      "comfyui" { if ($cls -and $cls.Hint -eq "comfyui") { $method = "stop-tree" } }
      "lmstudio" {
        $lmFamily = @("lm studio", "lmstudio", "lms", "lms-server", "llmster")
        if ($lmFamily -contains $nameNorm -or $nameNorm -eq "llama-server" -or $nameNorm -eq "llama_server" -or ($cls -and $cls.Hint -eq "lmstudio")) {
          $top = Get-ProcessStopRoot $rootPid $processes $lmFamily
          if ($null -ne $top.Proc) { $entryRoot = $top.Proc; $entryPid = [int]$top.Pid }
          $allowed = @($lmFamily) + @("llama-server", "llama_server"); $method = "lmstudio-cli-tree"
        }
      }
      "openai" {
        $flavor = [string]$snap.EngineFlavor
        if ($flavor -eq "vllm" -or $flavor -eq "sglang") {
          if ($nameNorm -match '^(com\.docker\.backend|docker|dockerd|docker desktop|docker-sandbox|vpnkit|wslrelay|wslhost|vmmem|vmmemwsl)$') { $method = "docker-stop" }
          elseif ($cls -and -not $cls.ProcessOnly -and (($flavor -eq "vllm" -and $cls.Label -eq "vLLM") -or ($flavor -eq "sglang" -and $cls.Label -eq "SGLang"))) { $method = "stop-tree" }
        }
      }
      default { }
    }
    if (-not $method) { $skipped += @{ Label = $label; Port = [int]$snap.Port; Reason = "not-stoppable" }; continue }
    $entries += @{ Key = [string]$snap.Id; Engine = $label; Kind = $kind; Flavor = [string]$snap.EngineFlavor; Port = [int]$snap.Port; Url = [string]$snap.Url; Pid = $entryPid; Method = $method; AllowedNames = @($allowed | Select-Object -Unique); CreationDate = [string]$entryRoot.CreationDate; RootName = [string]$entryRoot.Name }
  }
  return @{ Entries = @($entries); Skipped = @($skipped) }
}
function Invoke-OllamaModelUnload([string]$Url, [int]$TimeoutMs = 1300) {
  $out = @{ Ok = $false; Unloaded = @(); Errors = @() }
  $base = $Url.TrimEnd("/")
  $ps = Invoke-HttpJson ($base + "/api/ps") $TimeoutMs
  $models = Get-Field $ps "models"
  if ($null -eq $ps -or $null -eq $models) { $out.Errors += "/api/ps unavailable"; return $out }
  $out.Ok = $true; $seen = @{}
  foreach ($m in @(Get-List $models)) {
    $name = [string](Pick (Get-Field $m "name") (Get-Field $m "model"))
    if (-not $name -or $seen.ContainsKey($name)) { continue }
    $seen[$name] = $true
    $r = Invoke-HttpPostJson ($base + "/api/generate") @{ model = $name; keep_alive = 0 } ($TimeoutMs + 500)
    if ($r.Ok) { $out.Unloaded += $name } else { $out.Errors += ("unload " + $name + " failed") }
  }
  return $out
}
function Invoke-LocalEngineStop($snaps, $processes = $null) {
  $result = @{ Stopped = @(); Unloaded = @(); AlreadyStopped = @(); Skipped = @(); Errors = @(); Containers = @(); Notes = @() }
  $plan = Get-EngineStopPlan $snaps $processes
  $result.Skipped = @($plan.Skipped)
  foreach ($entry in @($plan.Entries)) {
    $label = ([string]$entry.Engine + " :" + [string]$entry.Port)
    try {
      if ($entry.Method -eq "docker-stop") {
        $found = Get-DockerStopContainers ([int]$entry.Port)
        if (-not $found.Ok) { $result.Errors += ($label + ": " + $found.Error); continue }
        if (@($found.Containers).Count -eq 0) { $result.AlreadyStopped += ($label + " :container-not-found"); continue }
        foreach ($c in @($found.Containers)) {
          $r = Invoke-CaptureProcess "docker.exe" ("stop --time 10 " + [string]$c.Id) 18000
          if ($r.Ok) { $result.Stopped += ($label + " :container " + $c.Name); $result.Containers += [string]$c.Name }
          else { $result.Errors += ($label + " :docker stop " + $c.Name + " failed") }
        }
        continue
      }
      if ($entry.Method -eq "ollama-unload-tree") {
        $u = Invoke-OllamaModelUnload ([string]$entry.Url)
        foreach ($m in @($u.Unloaded)) { $result.Unloaded += [string]$m }
        foreach ($e in @($u.Errors)) { $result.Notes += [string]$e }
      }
      $cliStopped = $false
      if ($entry.Method -eq "lmstudio-cli-tree") {
        $lms = Resolve-LmsCliPath
        if ($lms) {
          $r1 = Invoke-CaptureProcess $lms "server stop" 6000
          if ($r1.Ok) { $cliStopped = $true } else { $result.Notes += ("lms server stop: " + ([string]$r1.StdErr).Trim()) }
          $r2 = Invoke-CaptureProcess $lms "daemon down" 7000
          if ($r2.Ok) { $cliStopped = $true } else { $result.Notes += ("lms daemon down: " + ([string]$r2.StdErr).Trim()) }
          Start-Sleep -Milliseconds 250
        }
      }
      $stop = Stop-VerifiedProcessTree ([int]$entry.Pid) @($entry.AllowedNames) ([string]$entry.CreationDate) $processes
      if ($stop.Success) {
        if ($stop.AlreadyStopped -and $cliStopped) { $result.Stopped += ($label + " :CLI") }
        elseif ($stop.AlreadyStopped) { $result.AlreadyStopped += $label }
        else { $result.Stopped += ($label + " :PID " + [string]$entry.Pid) }
      } else { $result.Errors += ($label + ": " + $stop.Reason + " " + (@($stop.Errors) -join "; ")) }
    } catch { $result.Errors += ($label + ": " + $_.Exception.Message) }
  }
  return $result
}
function Format-StopResultText($result) {
  $lines = @("Stopped = " + @($result.Stopped).Count, "Unloaded = " + @($result.Unloaded).Count, "AlreadyStopped = " + @($result.AlreadyStopped).Count, "Skipped = " + @($result.Skipped).Count, "Errors = " + @($result.Errors).Count)
  foreach ($x in @($result.Stopped)) { $lines += "StoppedItem = " + [string]$x }
  foreach ($x in @($result.Unloaded)) { $lines += "UnloadedModel = " + [string]$x }
  foreach ($x in @($result.AlreadyStopped)) { $lines += "AlreadyStoppedItem = " + [string]$x }
  foreach ($x in @($result.Skipped)) { $lines += ("SkippedItem = " + [string]$x.Label + ":" + [string]$x.Port + " (" + [string]$x.Reason + ")") }
  foreach ($x in @($result.Errors)) { $lines += "ErrorItem = " + [string]$x }
  foreach ($x in @($result.Notes)) { $lines += "Note = " + [string]$x }
  return ($lines -join [Environment]::NewLine)
}

# ---- headless entry points and test hook -------------------------------------
if ($env:OVERLAY_LIBRARY_ONLY -eq "1" -or $env:OVERLAY_CORE_ONLY -eq "1") { return }
if ($StopEngines) {
  try {
    $stopState = Get-MonitorState
    $stopResult = Invoke-LocalEngineStop $stopState.Snaps
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    Write-Output (Format-StopResultText $stopResult)
    if (@($stopResult.Errors).Count -gt 0) { exit 1 } else { exit 0 }
  } catch {
    [Console]::Error.WriteLine("stop failed: " + $_.Exception.Message)
    exit 1
  }
}
if ($Snapshot -or $List) {
  try {
    $state = Get-MonitorState
    if ($List) {
      [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
      Write-Output (Format-ListText $state)
      exit 0
    }
    $viewToPrint = Get-RequestedView $state
    if ($null -eq $viewToPrint) {
      [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
      Write-Output ("EngineNotFound = " + $script:RequestedEngine)
      exit 2
    }
    $printState = @{ View = $viewToPrint; Online = $state.Online }
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    Write-Output (Format-SnapshotText $printState)
    exit 0
  } catch {
    [Console]::Error.WriteLine("snapshot failed: " + $_.Exception.Message)
    exit 1
  }
}

# ---- GUI (WPF, Windows PowerShell 5.1/STA) -----------------------------------
$mutexName = "Local\PolyStrataOverlayWidget"
if ($UiSelfTest) { $mutexName = "Local\PolyStrataOverlayWidgetSelfTest_" + $PID }
$script:Mutex = Enter-SingleInstance $mutexName
if ($null -eq $script:Mutex) { exit 0 }

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Engine Monitor" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" Width="384" SizeToContent="Height"
        ShowActivated="False" UseLayoutRounding="True" SnapsToDevicePixels="True"
        FontFamily="Segoe UI" Opacity="1">
  <Border x:Name="Root" CornerRadius="14" Background="#C90D131C" BorderBrush="#33FFFFFF" BorderThickness="1" Padding="14,9,14,11">
    <Border.Effect>
      <DropShadowEffect BlurRadius="16" ShadowDepth="2" Direction="270" Opacity="0.55" Color="#000000"/>
    </Border.Effect>
    <StackPanel>
      <Grid x:Name="DragBar" Background="Transparent" Cursor="SizeAll" ToolTip="Перетащить · колесо мыши — прозрачность">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Ellipse x:Name="Dot" Width="8" Height="8" Fill="#64748B" VerticalAlignment="Center" Margin="0,0,8,0"/>
        <TextBlock x:Name="TitleText" Grid.Column="1" Text="Движки" FontSize="13" FontWeight="SemiBold" Foreground="#F1F5F9" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="StateText" Grid.Column="2" Text="…" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="8,0,8,0"/>
        <Button x:Name="CollapseBtn" Grid.Column="3" Content="–" Width="22" Height="22" FontSize="13" FontFamily="Segoe UI" Foreground="#94A3B8" Background="Transparent" BorderThickness="0" Padding="0" Cursor="Hand" ToolTip="Свернуть в плашку" Focusable="False"/>
        <Button x:Name="CloseBtn" Grid.Column="4" Content="✕" Width="22" Height="22" FontSize="11" Foreground="#94A3B8" Background="Transparent" BorderThickness="0" Padding="0" Cursor="Hand" ToolTip="Закрыть" Focusable="False"/>
      </Grid>
      <Grid x:Name="SubRow" Margin="16,1,0,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="SubText" Text="подключение…" FontSize="10.5" Foreground="#7C8BA1" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
        <Button x:Name="IndexBtn" Grid.Column="1" Content="" FontFamily="Consolas" FontSize="10.5" Foreground="#64748B" Background="Transparent" BorderThickness="0" Padding="4,0,2,0" Cursor="Hand" ToolTip="Автовыбор" Focusable="False" VerticalAlignment="Center"/>
        <Button x:Name="PrevBtn" Grid.Column="2" Content="‹" Width="18" Height="18" FontSize="13" Foreground="#94A3B8" Background="Transparent" BorderThickness="0" Padding="0" Cursor="Hand" ToolTip="Предыдущий движок" Focusable="False" VerticalAlignment="Center"/>
        <Button x:Name="NextBtn" Grid.Column="3" Content="›" Width="18" Height="18" FontSize="13" Foreground="#94A3B8" Background="Transparent" BorderThickness="0" Padding="0" Cursor="Hand" ToolTip="Следующий движок" Focusable="False" VerticalAlignment="Center"/>
      </Grid>
      <StackPanel x:Name="BodyPanel">
        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom">
            <TextBlock x:Name="MainSpeed" Text="—" FontFamily="Consolas" FontSize="30" FontWeight="Bold" Foreground="#6EE7A7" VerticalAlignment="Bottom"/>
            <TextBlock x:Name="MainUnit" Text="" FontFamily="Consolas" FontSize="10.5" Foreground="#94A3B8" VerticalAlignment="Bottom" Margin="5,0,0,5"/>
          </StackPanel>
          <StackPanel Grid.Column="1" VerticalAlignment="Bottom" Margin="12,0,0,4">
            <TextBlock x:Name="Aux1" Text=" " FontSize="10.5" Foreground="#94A3B8" TextTrimming="CharacterEllipsis"/>
            <TextBlock x:Name="Aux2" Text=" " FontSize="10" Foreground="#64748B" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
          <StackPanel x:Name="RightPanel" Grid.Column="2" VerticalAlignment="Bottom">
            <TextBlock x:Name="RightLabel" Text="" FontSize="8.5" FontWeight="SemiBold" Foreground="#64748B" HorizontalAlignment="Right" Margin="0,0,1,0"/>
            <TextBlock x:Name="RightValue" Text="—" FontFamily="Consolas" FontSize="15" FontWeight="Bold" Foreground="#7DD3FC" HorizontalAlignment="Right"/>
          </StackPanel>
        </Grid>
        <Canvas x:Name="SparkCanvas" Height="24" Width="354" Margin="0,5,0,3" ClipToBounds="True" HorizontalAlignment="Left">
          <Line X1="0" Y1="12" X2="354" Y2="12" Stroke="#14FFFFFF" StrokeThickness="1"/>
          <Polyline x:Name="SparkLine" Stroke="#6EE7A7" StrokeThickness="1.5" StrokeLineJoin="Round"/>
        </Canvas>
        <StackPanel x:Name="Details" Margin="0,1,0,0"/>
        <Button x:Name="StopBtn" Content="Остановить движки и выйти" Height="28" Margin="0,9,0,0" FontFamily="Segoe UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#FCA5A5" Background="#24F87171" BorderBrush="#66F87171" BorderThickness="1" Cursor="Hand" Focusable="False" ToolTip="Выгрузить модели, остановить подтверждённые локальные движки и закрыть монитор"/>
      </StackPanel>
    </StackPanel>
  </Border>
</Window>
'@

try {
  $xmlReader = New-Object System.Xml.XmlNodeReader ([xml]$script:Xaml)
  $script:Win = [Windows.Markup.XamlReader]::Load($xmlReader)
} catch {
  try { Add-Content -LiteralPath $script:LogPath -Value ("{0} XAML load error: {1}" -f (Get-Date -Format "o"), $_.Exception.Message) -Encoding UTF8 } catch { }
  throw
}
$nb = { param($n) $script:Win.FindName($n) }
$script:Ui = @{
  Root = & $nb "Root"; Dot = & $nb "Dot"; TitleText = & $nb "TitleText"; StateText = & $nb "StateText"; CloseBtn = & $nb "CloseBtn"; CollapseBtn = & $nb "CollapseBtn"; DragBar = & $nb "DragBar"
  SubRow = & $nb "SubRow"; SubText = & $nb "SubText"; IndexBtn = & $nb "IndexBtn"; PrevBtn = & $nb "PrevBtn"; NextBtn = & $nb "NextBtn"
  BodyPanel = & $nb "BodyPanel"; MainSpeed = & $nb "MainSpeed"; MainUnit = & $nb "MainUnit"; Aux1 = & $nb "Aux1"; Aux2 = & $nb "Aux2"
  RightPanel = & $nb "RightPanel"; RightLabel = & $nb "RightLabel"; RightValue = & $nb "RightValue"; SparkCanvas = & $nb "SparkCanvas"; SparkLine = & $nb "SparkLine"; Details = & $nb "Details"; StopBtn = & $nb "StopBtn"
}
$bc = New-Object System.Windows.Media.BrushConverter
$script:ToneBrushes = @{
  green = $bc.ConvertFromString("#6EE7A7"); blue = $bc.ConvertFromString("#7DD3FC"); cyan = $bc.ConvertFromString("#7DD3FC")
  amber = $bc.ConvertFromString("#FBBF24"); red = $bc.ConvertFromString("#F87171"); slate = $bc.ConvertFromString("#94A3B8")
  dim = $bc.ConvertFromString("#7C8BA1"); muted = $bc.ConvertFromString("#94A3B8"); text = $bc.ConvertFromString("#CBD5E1")
}
$script:RuleBrush = $bc.ConvertFromString("#1AFFFFFF")
$script:IsCollapsed = $false
$script:ExpandedWidth = 384.0
$script:CollapsedWidth = 312.0
$script:CurrentWidth = 384.0
$script:LastDetailsKey = ""
$script:LastView = $null
$script:Update = $null

function Get-ToneBrush([string]$tone) {
  if ($script:ToneBrushes.ContainsKey($tone)) { return $script:ToneBrushes[$tone] }
  return $script:ToneBrushes["slate"]
}
function Set-CollapsedState([bool]$collapse) {
  if ($script:IsCollapsed -eq $collapse) { return }
  $right = [double]$script:Win.Left + [double]$script:CurrentWidth
  if ($collapse) { $script:ExpandedWidth = [double]$script:CurrentWidth; $newWidth = [double]$script:CollapsedWidth }
  else { $newWidth = [double]$script:ExpandedWidth }
  $script:Win.Width = $newWidth
  $script:CurrentWidth = $newWidth
  $script:Win.Left = $right - $newWidth
  $script:IsCollapsed = $collapse
  $vis = if ($collapse) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
  if ($collapse) {
    $script:Ui.BodyPanel.Visibility = [System.Windows.Visibility]::Collapsed
    $script:Ui.SubRow.Visibility = [System.Windows.Visibility]::Collapsed
    $script:Ui.CollapseBtn.Content = "▢"
    $script:Ui.CollapseBtn.ToolTip = "Развернуть монитор"
  } else {
    $script:Ui.BodyPanel.Visibility = [System.Windows.Visibility]::Visible
    $script:Ui.SubRow.Visibility = [System.Windows.Visibility]::Visible
    $script:Ui.CollapseBtn.Content = "–"
    $script:Ui.CollapseBtn.ToolTip = "Свернуть в плашку"
  }
}
function Set-Details($details) {
  $keyParts = @()
  foreach ($d in @($details)) { if ($d.Rule) { $keyParts += "R" } else { $keyParts += ($d.Tone + ":" + $d.Text) } }
  $key = $keyParts -join "|"
  if ($key -eq $script:LastDetailsKey) { return }
  $script:LastDetailsKey = $key
  $script:Ui.Details.Children.Clear()
  foreach ($d in @($details)) {
    if ($d.Rule) {
      $line = New-Object System.Windows.Controls.Border
      $line.Height = 1
      $line.Background = $script:RuleBrush
      $line.Margin = New-Object System.Windows.Thickness(0, 7, 0, 5)
      [void]$script:Ui.Details.Children.Add($line)
    } else {
      $tb = New-Object System.Windows.Controls.TextBlock
      $tb.Text = [string]$d.Text
      $tb.FontSize = 11
      $tb.Foreground = Get-ToneBrush ([string]$d.Tone)
      # Details are the explanatory bottom panel. Never clip them mid-word:
      # wrap at word boundaries and let the window's SizeToContent="Height" grow.
      $tb.TextTrimming = [System.Windows.TextTrimming]::None
      $tb.TextWrapping = [System.Windows.TextWrapping]::Wrap
      $tb.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
      $tb.ToolTip = [string]$d.Text
      [void]$script:Ui.Details.Children.Add($tb)
    }
  }
}
function Set-Spark($view) {
  $hist = @()
  if ($null -ne $view.Hist) { $hist = @($view.Hist) }
  if ($hist.Count -lt 2) { $script:Ui.SparkCanvas.Visibility = [System.Windows.Visibility]::Collapsed; return }
  $script:Ui.SparkCanvas.Visibility = [System.Windows.Visibility]::Visible
  $script:Ui.SparkLine.Stroke = Get-ToneBrush ([string]$view.MainTone)
  $maxV = 1.0
  foreach ($v in $hist) { try { if ([double]$v -gt $maxV) { $maxV = [double]$v } } catch { } }
  $pts = New-Object System.Windows.Media.PointCollection
  $w = 354.0; $h = 24.0; $n = $hist.Count
  for ($i = 0; $i -lt $n; $i++) {
    $val = 0.0
    try { $val = [double]$hist[$i] } catch { $val = 0.0 }
    $x = 1.0 + ($w - 2.0) * $i / ($n - 1)
    $y = $h - 2.0 - ($val / $maxV) * ($h - 5.0)
    $pts.Add([System.Windows.Point]::new($x, $y))
  }
  $script:Ui.SparkLine.Points = $pts
}
function Apply-View($v) {
  if ($null -eq $v) { $v = Format-NoEnginesView }
  $script:LastView = $v
  $ui = $script:Ui
  $ui.TitleText.Text = [string]$v.Name
  $ui.TitleText.ToolTip = [string]$v.Name
  $ui.StateText.Text = [string]$v.State
  $ui.StateText.Foreground = Get-ToneBrush ([string]$v.StateTone)
  $ui.Dot.Fill = Get-ToneBrush ([string]$v.Dot)
  $ui.SubText.Text = [string]$v.Sub
  $ui.SubText.ToolTip = [string]$v.Sub
  $ui.MainSpeed.Text = [string]$v.MainValue
  $ui.MainSpeed.Foreground = Get-ToneBrush ([string]$v.MainTone)
  $ui.MainUnit.Text = [string]$v.MainUnit
  $ui.Aux1.Text = [string]$v.Aux1
  $ui.Aux1.ToolTip = [string]$v.Aux1
  $ui.Aux2.Text = [string]$v.Aux2
  $ui.Aux2.ToolTip = [string]$v.Aux2
  $ui.RightLabel.Text = [string]$v.RightLabel
  $ui.RightValue.Text = [string]$v.RightValue
  $ui.RightValue.Foreground = Get-ToneBrush ([string]$v.RightTone)
  if ($v.RightLabel) { $ui.RightPanel.Visibility = [System.Windows.Visibility]::Visible } else { $ui.RightPanel.Visibility = [System.Windows.Visibility]::Collapsed }
  if ($v.Count -gt 1) {
    $ui.IndexBtn.Content = [string]$v.Position
    $ui.IndexBtn.Visibility = [System.Windows.Visibility]::Visible
    $ui.PrevBtn.Visibility = [System.Windows.Visibility]::Visible
    $ui.NextBtn.Visibility = [System.Windows.Visibility]::Visible
    $ui.PrevBtn.ToolTip = "Предыдущий движок"
    $ui.NextBtn.ToolTip = "Следующий движок"
    if ($v.Pinned) {
      $ui.IndexBtn.Foreground = Get-ToneBrush "cyan"
      $ui.IndexBtn.ToolTip = "Выбран вручную — нажмите, чтобы вернуть автовыбор"
    } else {
      $ui.IndexBtn.Foreground = Get-ToneBrush "dim"
      $ui.IndexBtn.ToolTip = "Автовыбор включён; стрелки ‹ › переключают движок"
    }
  } else {
    $ui.IndexBtn.Visibility = [System.Windows.Visibility]::Collapsed
    $ui.PrevBtn.Visibility = [System.Windows.Visibility]::Collapsed
    $ui.NextBtn.Visibility = [System.Windows.Visibility]::Collapsed
  }
  Set-Details $v.Details
  Set-Spark $v
}
$script:ApplyView = ${function:Apply-View}
$script:LastPollVersion = -1
$script:ForceRedraw = $false
$script:Update = {
  try {
    $shared = $script:PollShared
    if ($null -eq $shared) { return }
    $ver = [int]$shared.Version
    if (-not $script:ForceRedraw -and $ver -eq $script:LastPollVersion) { return }
    $script:ForceRedraw = $false
    $batch = $shared.Batch
    if ($null -eq $batch) { return }
    $script:LastPollVersion = $ver
    $state = Resolve-MonitorState $batch.Snaps ([double]$batch.Now)
    Apply-View $state.View
  } catch {
    try { Add-Content -LiteralPath $script:LogPath -Value ("{0} update error: {1} @ line {2}" -f (Get-Date -Format "o"), $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) -Encoding UTF8 } catch { }
  }
}

$script:Ui.DragBar.Add_MouseLeftButtonDown({ try { $script:Win.DragMove() } catch { } })
$script:Ui.CloseBtn.Add_Click({ try { $script:Win.Close() } catch { } })
$script:Ui.CollapseBtn.Add_Click({ try { Set-CollapsedState (-not $script:IsCollapsed) } catch { } })
$script:Ui.StopBtn.Add_Click({
  if ($script:StopInProgress) { return }
  $proceed = $false
  try {
    $snaps = @()
    if ($script:LastState -and $script:LastState.Snaps) { $snaps = @($script:LastState.Snaps) }
    $preview = Get-EngineStopPlan $snaps
    $targets = @($preview.Entries | ForEach-Object { "• " + [string]$_.Engine + " · порт " + [string]$_.Port } | Select-Object -Unique)
    $message = "Остановить загруженные модели, локальные движки и закрыть монитор?"
    if ($targets.Count -gt 0) { $message += "`n`nБудут остановлены:`n" + ($targets -join "`n") } else { $message += "`n`nСейчас не найдено движков, которые монитор умеет останавливать. Будет закрыт только сам монитор." }
    $message += "`n`nНезавершённые запросы и загруженные модели будут остановлены. Системные службы, Docker Desktop, чужие и неопознанные процессы не затрагиваются."
    $answer = [System.Windows.MessageBox]::Show($script:Win, $message, "Engine Monitor", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $proceed = $true
    $script:StopInProgress = $true
    $script:Ui.StopBtn.IsEnabled = $false
    $script:Ui.StopBtn.Content = "Останавливаю движки…"
    $script:LastStopResult = $null
    try {
      $fresh = Get-MonitorState
      $script:LastStopResult = Invoke-LocalEngineStop $fresh.Snaps
    } catch {
      try { Add-Content -LiteralPath $script:LogPath -Value ("{0} stop engines error: {1}" -f (Get-Date -Format "o"), $_.Exception.Message) -Encoding UTF8 } catch { }
    }
  } catch { } finally { if ($proceed) { try { $script:Win.Close() } catch { } } }
})
$script:Ui.NextBtn.Add_Click({
  try {
    $st = $script:LastState
    if ($null -eq $st -or @($st.Online).Count -lt 2) { return }
    $online = @($st.Online); $cur = -1
    for ($i = 0; $i -lt $online.Count; $i++) { if ($online[$i].Id -eq $st.Selected.Id) { $cur = $i; break } }
    if ($cur -lt 0) { return }
    $next = ($cur + 1) % $online.Count
    $script:ManualId = [string]$online[$next].Id
    $script:ForceRedraw = $true
    & $script:Update
  } catch { }
})
$script:Ui.PrevBtn.Add_Click({
  try {
    $st = $script:LastState
    if ($null -eq $st -or @($st.Online).Count -lt 2) { return }
    $online = @($st.Online); $cur = -1
    for ($i = 0; $i -lt $online.Count; $i++) { if ($online[$i].Id -eq $st.Selected.Id) { $cur = $i; break } }
    if ($cur -lt 0) { return }
    $prev = ($cur - 1 + $online.Count) % $online.Count
    $script:ManualId = [string]$online[$prev].Id
    $script:ForceRedraw = $true
    & $script:Update
  } catch { }
})
$script:Ui.IndexBtn.Add_Click({
  try {
    if ($script:ManualId) { $script:ManualId = ""; $script:ForceRedraw = $true; & $script:Update }
  } catch { }
})
$script:Win.Add_PreviewMouseDown({ try { [void]$script:Win.Activate(); [void]$script:Win.Focus() } catch { } })
$script:Win.Add_MouseWheel({
  param($s, $e)
  $d = if ($e.Delta -gt 0) { 0.07 } else { -0.07 }
  $op = $script:Win.Opacity + $d
  if ($op -lt 0.35) { $op = 0.35 }
  if ($op -gt 1.0) { $op = 1.0 }
  $script:Win.Opacity = $op
})
$script:Win.Add_KeyDown({ param($s, $e) if ($e.Key -eq [System.Windows.Input.Key]::Escape) { try { $script:Win.Close() } catch { } } })
$script:Win.Add_Loaded({
  try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($env:OVERLAY_UI_TEST_REPORT) { $script:Win.Left = -10000 } else { $script:Win.Left = $wa.Right - $script:Win.ActualWidth - 8 }
    $script:Win.Top = $wa.Top + 8
  } catch { }
})

# ---- optional in-process UI smoke (tests only; hidden off-screen) ------------
if ($UiSelfTest) {
  $script:UiTestReport = @{ ok = $false; steps = @(); error = "" }
  $script:UiTestSample = $null
  $script:Win.Add_Loaded({
    $report = @{ ok = $false; steps = @(); error = ""; expandedWidth = 0.0; collapsedWidth = 0.0; restoredWidth = 0.0; edgeDrift = 0.0 }
    try {
      $samples = @(
        @{ Id = "ollama|http://127.0.0.1:11434"; Kind = "ollama"; Name = "Ollama"; Url = "http://127.0.0.1:11434"; EndpointDisplay = "127.0.0.1:11434"; Port = 11434; Pid = 39720; Online = $true; Active = $false; Loaded = $true; Busy = 0.0; SupportsTps = $false; Version = "0.34.2"; Models = @(@{ Name = "qwen3-embedding:0.6b"; Vram = 2370652077; Context = 4096; Expires = $null; Family = "qwen3"; Params = "595.78M"; Quant = "Q8_0" }) },
        @{ Id = "comfyui|http://127.0.0.1:8189"; Kind = "comfyui"; Name = "ComfyUI"; Url = "http://127.0.0.1:8189"; EndpointDisplay = "127.0.0.1:8189"; Port = 8189; Pid = 76688; Online = $true; Active = $false; Loaded = $false; Busy = 0.0; SupportsTps = $false; Version = "0.48.0"; Running = 0; Pending = 0; QueueKnown = $true; Devices = @(@{ Name = "cuda:0 NVIDIA GeForce RTX 3070 : cudaMallocAsync"; VramTotal = 8589279232; VramFree = 7459569664 }); RamTotal = 34279034880; RamFree = 18852143104; Torch = "2.14.1+cu126"; Python = "3.11.18" },
        @{ Id = "llamacpp|http://127.0.0.1:54078"; Kind = "llamacpp"; Name = "llama.cpp"; Url = "http://127.0.0.1:54078"; EndpointDisplay = "127.0.0.1:54078"; Port = 54078; Pid = 11111; Online = $true; Active = $true; Loaded = $true; Busy = 100.0; SupportsTps = $true; ModelName = "qwen3-demo.gguf"; Quant = "Q4_K_M"; Ctx = 8192; SlotsKnown = $true; TotalSlots = 1; BusyCount = 1; MainTps = 42.5; Live = $true; MeanTps = 41.8; DecodeTotal = 128; PromptTokens = 512; PromptProcessed = 512; PromptCache = 256 }
      )
      $script:UiTestSample = Format-View $samples[0] 1 3 $false $null
      Apply-View $script:UiTestSample
      $script:LastState = @{ Online = $samples; Selected = $samples[0] }
      $script:ManualId = ""
      $script:Win.UpdateLayout()
      $report.expandedWidth = [double]$script:Win.Width
      $report.title = [string]$script:Ui.TitleText.Text
      $report.position = [string]$script:Ui.IndexBtn.Content
      $report.detailRows = $script:Ui.Details.Children.Count
      $report.stopButtonText = [string]$script:Ui.StopBtn.Content
      $report.stopButtonEnabled = [bool]$script:Ui.StopBtn.IsEnabled
      $report.stopButtonTooltip = [string]$script:Ui.StopBtn.ToolTip
      $report.stopButtonVisible = ($script:Ui.StopBtn.Visibility.ToString() -eq "Visible" -and [double]$script:Ui.StopBtn.ActualHeight -ge 24)
      if ($env:OVERLAY_UI_TEST_PNG) {
        try {
          $root = $script:Ui.Root
          $w = [int][math]::Ceiling($root.ActualWidth); $h = [int][math]::Ceiling($root.ActualHeight)
          $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
          $dv = New-Object System.Windows.Media.DrawingVisual
          $dc = $dv.RenderOpen()
          $bg = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(16, 22, 33))
          $dc.DrawRectangle($bg, $null, (New-Object System.Windows.Rect(0, 0, $w, $h)))
          $vb = New-Object System.Windows.Media.VisualBrush($root)
          $vb.Stretch = [System.Windows.Media.Stretch]::None
          $dc.DrawRectangle($vb, $null, (New-Object System.Windows.Rect(0, 0, $w, $h)))
          $dc.Close()
          $rtb.Render($dv)
          $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
          $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
          $fs = [System.IO.File]::Create([string]$env:OVERLAY_UI_TEST_PNG)
          try { $enc.Save($fs) } finally { $fs.Dispose() }
          $report.render = @{ width = $w; height = $h; path = [string]$env:OVERLAY_UI_TEST_PNG }
        } catch { $report.renderError = $_.Exception.Message }
      }
      # --- adaptive bottom panel: wrapped text must grow the auto-height window ---
      $script:Win.UpdateLayout()
      $report.initialHeight = [double]$script:Win.ActualHeight
      $makeWrapProbe = {
        param([string]$detail)
        $pv = New-View
        $pv.Name = "Проверка текста"; $pv.Kind = "probe"; $pv.EngineId = "probe|wrap"; $pv.State = "PASS"; $pv.StateTone = "green"; $pv.Dot = "green"
        $pv.Sub = "перенос нижней панели"; $pv.MainValue = "123.4"; $pv.MainTone = "green"; $pv.MainUnit = "tok/s"; $pv.Aux1 = "проверка"; $pv.Aux2 = ""
        $pv.RightLabel = "PREFILL"; $pv.RightValue = "—"; $pv.Position = "1/1"; $pv.Count = 1
        $pv.Details = @((New-Detail $detail "text"))
        return $pv
      }
      $shortDetail = "Короткая строка нижней панели."
      $longDetail = "Монитор продолжает опрос и вернётся к данным, когда сервер поднимется. " + "Монитор продолжает опрос и вернётся к данным, когда сервер поднимется. " + "Монитор продолжает опрос и вернётся к данным, когда сервер поднимется. " + "Монитор продолжает опрос и вернётся к данным, когда сервер поднимется."
      Apply-View (& $makeWrapProbe $shortDetail)
      $script:Win.UpdateLayout()
      $shortBox = @($script:Ui.Details.Children | Where-Object { $_ -is [System.Windows.Controls.TextBlock] })[0]
      $report.wrapShortHeight = [double]$script:Win.ActualHeight
      $report.wrapShortTextHeight = [double]$shortBox.ActualHeight
      Apply-View (& $makeWrapProbe $longDetail)
      $script:Win.UpdateLayout()
      $longBox = @($script:Ui.Details.Children | Where-Object { $_ -is [System.Windows.Controls.TextBlock] })[0]
      $report.wrapLongHeight = [double]$script:Win.ActualHeight
      $report.wrapLongTextHeight = [double]$longBox.ActualHeight
      $report.wrapLongTextWidth = [double]$longBox.ActualWidth
      $report.wrapAvailableWidth = [double]$script:Ui.Details.ActualWidth
      $report.wrapLineGrowth = [math]::Round($report.wrapLongTextHeight - $report.wrapShortTextHeight, 2)
      $report.wrapWindowGrowth = [math]::Round($report.wrapLongHeight - $report.wrapShortHeight, 2)
      $report.wrapPropsOk = ($longBox.TextWrapping.ToString() -eq "Wrap" -and $longBox.TextTrimming.ToString() -eq "None" -and $longBox.Text -eq $longDetail -and $longBox.ActualHeight -gt 0)
      $report.wrapWidthOk = ($longBox.ActualWidth -le ($script:Ui.Details.ActualWidth + 0.5) -and $longBox.ActualWidth -gt 100)
      Apply-View $script:UiTestSample
      $script:Win.UpdateLayout()
      $report.wrapRestoredHeight = [double]$script:Win.ActualHeight
      $report.wrapRestoredOk = ([math]::Abs($report.wrapRestoredHeight - $report.initialHeight) -lt 0.6)
      $rightBefore = [double]$script:Win.Left + [double]$script:Win.Width
      $script:Ui.CollapseBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
      $script:Win.UpdateLayout()
      $report.collapsedWidth = [double]$script:Win.Width
      $report.collapsed = ($script:IsCollapsed -and $script:Ui.BodyPanel.Visibility.ToString() -eq "Collapsed" -and $script:Ui.SubRow.Visibility.ToString() -eq "Collapsed")
      $report.collapseButton = [string]$script:Ui.CollapseBtn.Content
      $rightCollapsed = [double]$script:Win.Left + [double]$script:Win.Width
      $script:Ui.CollapseBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
      $script:Win.UpdateLayout()
      $report.restoredWidth = [double]$script:Win.Width
      $report.restored = ((-not $script:IsCollapsed) -and $script:Ui.BodyPanel.Visibility.ToString() -eq "Visible" -and $script:Ui.SubRow.Visibility.ToString() -eq "Visible")
      $rightRestored = [double]$script:Win.Left + [double]$script:Win.Width
      $report.edgeDrift = [math]::Abs($rightRestored - $rightBefore)
      $savedUpdate = $script:Update
      $script:Update = { }
      try {
        $script:Ui.NextBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
        $report.nextPinned = [string]$script:ManualId
        $script:ManualId = ""
        $script:Ui.PrevBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
        $report.prevPinned = [string]$script:ManualId
        $report.nextCorrect = ($report.nextPinned -eq [string]$samples[1].Id)
        $report.prevCorrect = ($report.prevPinned -eq [string]$samples[2].Id)
        $script:Ui.IndexBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
        $report.indexCleared = (-not $script:ManualId)
      } finally { $script:Update = $savedUpdate }
      $stopOk = ($report.stopButtonText -eq "Остановить движки и выйти" -and $report.stopButtonEnabled -and $report.stopButtonVisible -and $report.stopButtonTooltip -match "Выгрузить модели")
      $visualOk = ($report.title -eq "Ollama" -and $report.position -eq "1/3" -and $report.collapsed -and $report.restored -and $report.edgeDrift -lt 0.05 -and $report.collapseButton -eq "▢" -and $report.nextCorrect -and $report.prevCorrect -and $report.indexCleared -and $stopOk)
      $closeMode = "button"
      if ($env:OVERLAY_UI_TEST_CLOSE_MODE -eq "esc") { $closeMode = "esc" }
      $report.closeMode = $closeMode
      if ($closeMode -eq "esc") {
        $src = [System.Windows.PresentationSource]::FromVisual($script:Win)
        $keyArgs = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, [System.Windows.Input.Key]::Escape)
        $keyArgs.RoutedEvent = [System.Windows.Input.Keyboard]::KeyDownEvent
        [void]$script:Win.RaiseEvent($keyArgs)
      } else {
        $script:Ui.CloseBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
      }
      $report.closed = (-not $script:Win.IsVisible)
      $report.ok = ($visualOk -and $report.closed)
      $report.steps = @("render", "collapse", "restore", "next", "prev", "index-auto", ("close-" + $closeMode))
    } catch {
      $report.error = $_.Exception.Message
    }
    $script:UiTestReport = $report
    try { $script:Win.Close() } catch { }
  })
  try { [void]$script:Win.ShowDialog() } catch { $script:UiTestReport.error = $_.Exception.Message }
  try {
    $target = $env:OVERLAY_UI_TEST_REPORT
    if (-not $target) { $target = Join-Path $PSScriptRoot "ui-test-report.json" }
    $json = $script:UiTestReport | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($target, $json, (New-Object System.Text.UTF8Encoding($false)))
    if ($script:UiTestReport.ok) { exit 0 } else { exit 1 }
  } catch { exit 1 }
}

try { Initialize-PollWorker } catch {
  try { Add-Content -LiteralPath $script:LogPath -Value ("{0} poll worker error: {1}" -f (Get-Date -Format "o"), $_.Exception.Message) -Encoding UTF8 } catch { }
}
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds([Math]::Min(120, $script:IntervalMs))
$script:Timer.Add_Tick({ & $script:Update })
$script:Timer.Start()
& $script:Update
[void]$script:Win.ShowDialog()
$script:Timer.Stop()
Stop-PollWorker
