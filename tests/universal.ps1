# Adapter integration tests against local Node fixture servers (Windows PowerShell 5.1).
# Only 127.0.0.1. No real engines are contacted, started, stopped or configured.
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$overlay = Join-Path $repo "strata-overlay.ps1"
$nodes = (Get-Command node -ErrorAction Stop).Source
$ps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$script:Checks = 0
$script:Failures = New-Object System.Collections.ArrayList
$script:Mocks = New-Object System.Collections.ArrayList
$usedPorts = New-Object 'System.Collections.Generic.HashSet[int]'
function Assert-True($cond, [string]$msg) {
  $script:Checks++
  if (-not $cond) { [void]$script:Failures.Add($msg); Write-Output ("FAIL: " + $msg) }
}
function Assert-Eq($actual, $expected, [string]$msg) {
  $script:Checks++
  if ($actual -cne $expected) { [void]$script:Failures.Add($msg + " — expected [" + $expected + "], actual [" + $actual + "]"); Write-Output ("FAIL: " + $msg + " — expected [" + $expected + "], actual [" + $actual + "]") }
}
function Assert-Contains([string]$text, [string]$needle, [string]$msg) {
  $script:Checks++
  if ($text -notlike "*$needle*") { [void]$script:Failures.Add($msg + " — missing [" + $needle + "]"); Write-Output ("FAIL: " + $msg + " — missing [" + $needle + "]`n--- output ---`n" + $text) }
}
function Assert-NotContains([string]$text, [string]$needle, [string]$msg) {
  $script:Checks++
  if ($text -like "*$needle*") { [void]$script:Failures.Add($msg + " — unexpectedly found [" + $needle + "]"); Write-Output ("FAIL: " + $msg + " — unexpectedly found [" + $needle + "]") }
}
function Get-FreePort {
  for ($try = 0; $try -lt 20; $try++) {
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $l.Start()
    $p = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port
    $l.Stop()
    if ($usedPorts.Add([int]$p)) { return [int]$p }
  }
  throw "Could not allocate a free loopback port"
}
function Wait-Tcp([int]$port, $proc) {
  for ($i = 0; $i -lt 80; $i++) {
    if ($proc -and $proc.HasExited) { throw ("Mock exited early with code " + $proc.ExitCode + " on port " + $port) }
    $client = $null
    try {
      $client = New-Object System.Net.Sockets.TcpClient
      $iar = $client.BeginConnect("127.0.0.1", $port, $null, $null)
      if ($iar.AsyncWaitHandle.WaitOne(120)) { $client.EndConnect($iar); return }
    } catch { } finally { if ($client) { $client.Close() } }
    Start-Sleep -Milliseconds 80
  }
  throw ("Mock did not listen on port " + $port)
}
function Start-Mock([string]$file, [string]$mode, [int]$port) {
  $argLine = '"' + $file + '"'
  if ($mode) { $argLine += " " + $mode }
  $argLine += " " + $port
  $proc = Start-Process -FilePath $nodes -ArgumentList $argLine -PassThru -WindowStyle Hidden
  [void]$script:Mocks.Add($proc)
  Wait-Tcp $port $proc
  return $proc
}
function Run-Overlay([string[]]$Arguments) {
  $all = @($Arguments)
  $out = & $ps -NoProfile -ExecutionPolicy Bypass -File $overlay @all 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw ("Overlay exited " + $LASTEXITCODE + "`n" + $out) }
  return $out
}
$oldKey = $env:POLYSTRATA_API_KEY
$oldConfig = $env:POLYSTRATA_CONFIG
$oldExtra = $env:OVERLAY_EXTRA_ENDPOINTS
$oldLib = $env:OVERLAY_LIBRARY_ONLY
$oldMockKey = $env:MOCK_API_KEY
try {
  $testKey = "mock-key-for-tests"
  $env:POLYSTRATA_API_KEY = $testKey
  $env:POLYSTRATA_CONFIG = ""
  $env:OVERLAY_EXTRA_ENDPOINTS = ""
  $env:MOCK_API_KEY = $testKey
  $deadPort = Get-FreePort
  $deadUrl = "http://127.0.0.1:" + $deadPort
  $mockFile = Join-Path $PSScriptRoot "mock-engines.mjs"
  $polyFile = Join-Path $PSScriptRoot "mock-server.mjs"

  $ollamaPort = Get-FreePort; $ollamaUrl = "http://127.0.0.1:" + $ollamaPort
  [void](Start-Mock $mockFile "ollama" $ollamaPort)
  $comfyPort = Get-FreePort; $comfyUrl = "http://127.0.0.1:" + $comfyPort
  [void](Start-Mock $mockFile "comfy-busy" $comfyPort)
  $llamaPort = Get-FreePort; $llamaUrl = "http://127.0.0.1:" + $llamaPort
  [void](Start-Mock $mockFile "llama" $llamaPort)
  $lm1Port = Get-FreePort; $lm1Url = "http://127.0.0.1:" + $lm1Port
  [void](Start-Mock $mockFile "lmstudio-v1" $lm1Port)
  $lm0Port = Get-FreePort; $lm0Url = "http://127.0.0.1:" + $lm0Port
  [void](Start-Mock $mockFile "lmstudio-v0" $lm0Port)
  $openaiPort = Get-FreePort; $openaiUrl = "http://127.0.0.1:" + $openaiPort
  [void](Start-Mock $mockFile "openai" $openaiPort)
  $authPort = Get-FreePort; $authUrl = "http://127.0.0.1:" + $authPort
  [void](Start-Mock $mockFile "openai-nokey" $authPort)
  $badPort = Get-FreePort; $badUrl = "http://127.0.0.1:" + $badPort
  [void](Start-Mock $mockFile "badjson" $badPort)
  $unknownLmPort = Get-FreePort; $unknownLmUrl = "http://127.0.0.1:" + $unknownLmPort
  [void](Start-Mock $mockFile "lmstudio-v1-unknown" $unknownLmPort)
  $badShapePort = Get-FreePort; $badShapeUrl = "http://127.0.0.1:" + $badShapePort
  [void](Start-Mock $mockFile "openai-badshape" $badShapePort)
  $hangPort = Get-FreePort; $hangUrl = "http://127.0.0.1:" + $hangPort
  [void](Start-Mock $mockFile "hang" $hangPort)
  $noDecodedPort = Get-FreePort; $noDecodedUrl = "http://127.0.0.1:" + $noDecodedPort
  [void](Start-Mock $mockFile "llama-no-decoded" $noDecodedPort)
  $prefillPort = Get-FreePort; $prefillUrl = "http://127.0.0.1:" + $prefillPort
  [void](Start-Mock $mockFile "llama-prefill" $prefillPort)
  $ps503Port = Get-FreePort; $ps503Url = "http://127.0.0.1:" + $ps503Port
  [void](Start-Mock $mockFile "ollama-ps503" $ps503Port)
  $badQueuePort = Get-FreePort; $badQueueUrl = "http://127.0.0.1:" + $badQueuePort
  [void](Start-Mock $mockFile "comfy-badqueue" $badQueuePort)
  $polyPort = Get-FreePort; $polyUrl = "http://127.0.0.1:" + $polyPort
  [void](Start-Mock $polyFile "" $polyPort)

  # --- Ollama: loaded residency, footprint, context; no invented tps from /api/ps ---
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $ollamaUrl)
  Assert-Contains $out "Engine = Ollama" "Ollama detected via extra endpoint"
  Assert-Contains $out "Kind = ollama" "Ollama adapter selected"
  Assert-Contains $out "Online = True" "Ollama online"
  Assert-Contains $out "State = загружена" "Ollama loaded state"
  Assert-Contains $out "Speed = 2.2" "Ollama VRAM-resident footprint"
  Assert-Contains $out "MainUnit = ГиБ VRAM" "Ollama footprint unit"
  Assert-Contains $out "RightValue = 1" "Ollama model count"
  Assert-Contains $out "qwen3-embedding:0.6b" "Ollama model name"
  Assert-Contains $out "VRAM 2.2 ГиБ · контекст 4 096 ток. · до " "Ollama residency details"
  Assert-Contains $out "API Ollama их не отдаёт" "Ollama API limit disclosed"
  Assert-Contains $out "Engines = 1" "Dead configured PolyStrata is not counted as a running engine"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $ps503Url)
  Assert-Contains $out "Engine = Ollama" "Ollama version endpoint still identifies engine when /api/ps fails"
  Assert-Contains $out "State = нет данных" "Ollama failed /api/ps is unknown residency, not idle"
  Assert-Contains $out "Speed = —" "Ollama failed /api/ps does not show zero loaded"
  Assert-Contains $out "RightValue = —" "Ollama failed /api/ps model count is dash"
  Assert-Contains $out "Aux1 = список моделей недоступен" "Ollama unknown residency explains missing list"
  Assert-Contains $out "/api/ps не вернул список моделей — резидентность неизвестна" "Ollama failed residency probe disclosed"
  Assert-NotContains $out "State = idle" "Ollama 503 is never rendered as confirmed idle"
  Assert-NotContains $out "модель сейчас не загружена" "Ollama 503 never claims the model is unloaded"

  # --- ComfyUI: queue + devices + RAM from the real fixture shapes ---------------
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $comfyUrl)
  Assert-Contains $out "Engine = ComfyUI" "ComfyUI detected"
  Assert-Contains $out "Kind = comfyui" "ComfyUI adapter selected"
  Assert-Contains $out "State = выполняет 1" "ComfyUI running queue"
  Assert-Contains $out "Speed = 1" "ComfyUI running count as hero metric"
  Assert-Contains $out "RightLabel = ОЖИДАЕТ" "ComfyUI pending label"
  Assert-Contains $out "RightValue = 2" "ComfyUI pending count"
  Assert-Contains $out "NVIDIA GeForce RTX 3070" "ComfyUI device name cleaned"
  Assert-Contains $out "VRAM 1.1 / 8.0 ГиБ" "ComfyUI VRAM budget"
  Assert-Contains $out "очередь: выполняется 1 · ожидает 2" "ComfyUI queue details"
  Assert-Contains $out "PyTorch 2.14.1+cu126" "ComfyUI torch version"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $badQueueUrl)
  Assert-Contains $out "Engine = ComfyUI" "ComfyUI stats-only response still identifies engine"
  Assert-Contains $out "State = отвечает" "ComfyUI incomplete /queue payload is not confirmed idle"
  Assert-Contains $out "Speed = —" "ComfyUI incomplete queue does not show zero running"
  Assert-Contains $out "RightValue = —" "ComfyUI incomplete queue does not show zero pending"
  Assert-Contains $out "очередь недоступна: /queue не ответил или вернул неожиданную форму" "ComfyUI bad queue shape disclosed"
  Assert-NotContains $out "State = idle" "ComfyUI queue without expected fields is never rendered idle"

  # --- llama.cpp: model/context/slots/prompt, then real two-poll slot delta ------
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $llamaUrl)
  Assert-Contains $out "Engine = llama.cpp" "llama.cpp detected via /props"
  Assert-Contains $out "State = generating" "llama.cpp busy slot"
  Assert-Contains $out "Speed = —" "single snapshot does not fabricate a rate"
  Assert-Contains $out "Sub = Qwen3-Demo-Q4_K_M · Q4_K_M · ctx 8.2k" "llama.cpp model/quant/context"
  Assert-Contains $out "RightLabel = PREFILL" "llama.cpp right panel is prefill"
  Assert-Contains $out "RightValue = —" "llama.cpp single poll does not invent prefill speed"
  Assert-Contains $out "слотов 2 · занято 1" "llama.cpp occupied/total slots in details"
  Assert-Contains $out "промпт 512 ток. · обработано 512 · кэш 256" "llama.cpp prompt progress/cache"
  Assert-Contains $out "сгенерировано " "llama.cpp decoded counter"
  Assert-Contains $out "оценка по приросту n_decoded" "llama.cpp rate derivation disclosed"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $noDecodedUrl)
  Assert-Contains $out "Engine = llama.cpp" "llama.cpp without n_decoded still identified"
  Assert-Contains $out "State = generating" "llama.cpp busy slot known without n_decoded"
  Assert-Contains $out "Speed = —" "llama.cpp missing n_decoded has no rate"
  Assert-Contains $out "Aux1 = ожидание запроса" "llama.cpp missing n_decoded not called live estimate"
  Assert-Contains $out "сгенерировано — ток." "llama.cpp missing n_decoded counter is dash"
  Assert-NotContains $out "живая оценка" "llama.cpp missing n_decoded never claims live throughput"
  Assert-NotContains $out "сгенерировано 0 ток." "llama.cpp missing n_decoded never fabricated as zero"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $prefillUrl)
  Assert-Contains $out "State = generating" "llama.cpp prompt processing is active"
  Assert-Contains $out "RightLabel = PREFILL" "llama.cpp prefill panel during prompt processing"
  Assert-Contains $out "RightValue = —" "llama.cpp one poll has no prefill delta yet"

  # --- LM Studio current native v1 and legacy v0 fallback -----------------------
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $lm1Url)
  Assert-Contains $out "Engine = LM Studio" "LM Studio v1 detected"
  Assert-Contains $out "Kind = lmstudio" "LM Studio native adapter selected"
  Assert-Contains $out "State = загружена" "LM Studio v1 loaded_instances"
  Assert-Contains $out "Speed = 1" "LM Studio v1 loaded model count"
  Assert-Contains $out "RightValue = 2" "LM Studio v1 total catalog"
  Assert-Contains $out "Qwen3 8B Instruct" "LM Studio v1 display_name"
  Assert-Contains $out "Qwen3 8B Instruct — loaded · ctx 32.8k · Q4_K_M" "LM Studio v1 loaded metadata"
  Assert-Contains $out "Embed Small — not-loaded" "LM Studio v1 unloaded model listed honestly"
  Assert-Contains $out "LM Studio /api/v1/models" "LM Studio v1 source named"
  Assert-NotContains $out "tok/s — оценка" "LM Studio v1 no fabricated rate"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $lm0Url)
  Assert-Contains $out "Engine = LM Studio" "LM Studio v0 fallback detected"
  Assert-Contains $out "State = загружена" "LM Studio v0 state parsed"
  Assert-Contains $out "legacy-model" "LM Studio v0 model shown"
  Assert-Contains $out "LM Studio /api/v0/models" "LM Studio v0 source named"

  # --- Generic OpenAI-compatible inventory ---------------------------------------
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $openaiUrl)
  Assert-Contains $out "Engine = OpenAI API" "generic OpenAI-compatible detected"
  Assert-Contains $out "Kind = openai" "generic adapter selected"
  Assert-Contains $out "State = отвечает" "generic API reachable"
  Assert-Contains $out "Speed = 2" "generic API model count"
  Assert-Contains $out "MainUnit = моделей в API" "generic model count unit"
  Assert-Contains $out "RightValue = $openaiPort" "generic API port"
  Assert-Contains $out "mock/qwen3-8b" "generic first model"
  Assert-Contains $out "mock/embed-small" "generic second model listed"
  Assert-Contains $out "скорость, очередь и VRAM через этот API не передаются" "generic API limits disclosed"

  # --- Malformed JSON and dead configured PolyStrata do not crash or block ------
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $badUrl)
  Assert-Contains $out "State = нет связи" "bad JSON is ignored, no crash"
  Assert-Contains $out "Engines = 0" "bad endpoint not counted"
  Assert-Contains $out "Engine = PolyStrata" "configured offline placeholder retained"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $unknownLmUrl)
  Assert-Contains $out "Engines = 0" "unknown LM Studio v1 shape is not misclassified"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $deadUrl, "-ExtraEndpoint", $badShapeUrl)
  Assert-Contains $out "Engines = 0" "OpenAI data object (non-array) is not accepted"

  # --- Authenticated PolyStrata works; its key never goes to discovered engines --
  $out = Run-Overlay @("-List", "-NoDiscovery", "-BaseUrl", $authUrl)
  Assert-Contains $out "online=False" "non-PolyStrata configured endpoint stays an offline placeholder"
  Assert-Contains $out "COUNT=0" "non-PolyStrata configured endpoint is not counted"
  $seen = Invoke-RestMethod -Uri ($authUrl + "/__seen") -TimeoutSec 5
  Assert-True ($seen.authSeen -eq $false) "key is not sent to a configured endpoint that answers as a normal non-PolyStrata API"
  $out = Run-Overlay @("-List", "-NoDiscovery", "-BaseUrl", $polyUrl, "-ExtraEndpoint", $authUrl)
  Assert-Contains $out 'kind=polystrata name="PolyStrata" online=True active=True loaded=True' "authenticated PolyStrata reachable"
  Assert-Contains $out 'kind=openai name="OpenAI API" online=True' "second engine reachable in same run"
  Assert-Contains $out "COUNT=2" "both configured and extra engines counted"
  Assert-NotContains $out $testKey "API key never appears in list output"
  $seen = Invoke-RestMethod -Uri ($authUrl + "/__seen") -TimeoutSec 5
  Assert-True ($seen.authSeen -eq $false) "PolyStrata key was not sent to another endpoint"
  $out = Run-Overlay @("-Snapshot", "-NoDiscovery", "-BaseUrl", $polyUrl, "-ExtraEndpoint", $authUrl, "-Engine", "polystrata")
  Assert-Contains $out "Speed = 93.7" "PolyStrata authenticated snapshot still complete"
  Assert-NotContains $out $testKey "API key never appears in snapshot output"
  Assert-Contains $out "Line5 = GPU 91% · 59°C · 163 Вт · VRAM 7.1/8.0 ГиБ" "PolyStrata GPU row kept"
  $logPath = Join-Path $repo "overlay.log"
  if (Test-Path -LiteralPath $logPath) {
    $logText = Get-Content -LiteralPath $logPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    Assert-NotContains ([string]$logText) $testKey "API key never written to overlay.log"
  }

  # --- Library-level integration: llama.cpp delta and Ollama runner enrichment ---
  $env:OVERLAY_LIBRARY_ONLY = "1"
  . $overlay
  if ($null -eq $oldLib) { Remove-Item Env:OVERLAY_LIBRARY_ONLY -ErrorAction SilentlyContinue } else { $env:OVERLAY_LIBRARY_ONLY = $oldLib }
  $llamaDesc = @{ Id = "llamacpp|" + $llamaUrl; Kind = "llamacpp"; Name = "llama.cpp"; Url = $llamaUrl; Port = $llamaPort; Pid = 0; EndpointDisplay = ("127.0.0.1:" + $llamaPort); Configured = $false; ChildUrls = @() }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $l1 = Get-LlamaSnapshot $llamaDesc; $t1 = $sw.Elapsed.TotalSeconds
  Start-Sleep -Milliseconds 260
  $l2 = Get-LlamaSnapshot $llamaDesc; $t2 = $sw.Elapsed.TotalSeconds
  Assert-True ($l1.Online -and $l2.Online) "llama.cpp HTTP snapshots online"
  Assert-True ([double]$l2.DecodeTotal -gt [double]$l1.DecodeTotal) "mock llama.cpp decode counter advances between polls"
  $rateState = $null
  $rateState = Update-LlamaRate $l1 $rateState $t1
  $rateState = Update-LlamaRate $l2 $rateState $t2
  Assert-True ($null -eq $l1.MainTps -and $null -eq $l1.LiveTps) "first llama.cpp poll has no rate"
  Assert-True ($null -ne $l2.LiveTps -and [double]$l2.LiveTps -gt 0) ("llama.cpp real two-poll delta yields positive tok/s, got " + $l2.LiveTps)
  Assert-True ($null -ne $l2.MeanTps -and [double]$l2.MeanTps -gt 0) "llama.cpp mean updated from measured samples"
  $ollamaDesc = @{ Id = "ollama|" + $ollamaUrl; Kind = "ollama"; Name = "Ollama"; Url = $ollamaUrl; Port = $ollamaPort; Pid = 0; EndpointDisplay = ("127.0.0.1:" + $ollamaPort); Configured = $false; ChildUrls = @($llamaUrl) }
  $sw.Restart()
  $o1 = Get-OllamaSnapshot $ollamaDesc; $ot1 = $sw.Elapsed.TotalSeconds
  Start-Sleep -Milliseconds 260
  $o2 = Get-OllamaSnapshot $ollamaDesc; $ot2 = $sw.Elapsed.TotalSeconds
  Assert-True ($o1.Online -and $o1.Models.Count -eq 1) "Ollama residency parsed alongside runner"
  Assert-True ($o1.RunnerObserved -and $o1.SupportsTps -and $o1.Active) "Ollama runner /slots enrichment active"
  Assert-True ([double]$o2.DecodeTotal -gt [double]$o1.DecodeTotal) "Ollama runner decode counter advances"
  $orate = $null
  $orate = Update-LlamaRate $o1 $orate $ot1
  $orate = Update-LlamaRate $o2 $orate $ot2
  Assert-True ($null -ne $o2.LiveTps -and [double]$o2.LiveTps -gt 0) ("Ollama child /slots delta yields positive tok/s, got " + $o2.LiveTps)
  $v = Format-OllamaView $o2
  Assert-True ($v.State -eq "generating" -and $v.MainUnit -eq "tok/s") "Ollama view switches to measured live rates when runner observed"
  Assert-Contains (($v.Details | Where-Object { -not $_.Rule } | ForEach-Object { $_.Text }) -join "`n") "runner /slots" "Ollama view names runner source"
  $noDecDesc = @{ Id = "llamacpp|" + $noDecodedUrl; Kind = "llamacpp"; Name = "llama.cpp"; Url = $noDecodedUrl; Port = $noDecodedPort; Pid = 0; EndpointDisplay = ("127.0.0.1:" + $noDecodedPort); Configured = $false; ChildUrls = @() }
  $sw.Restart()
  $n1 = Get-LlamaSnapshot $noDecDesc; $nt1 = $sw.Elapsed.TotalSeconds
  Start-Sleep -Milliseconds 260
  $n2 = Get-LlamaSnapshot $noDecDesc; $nt2 = $sw.Elapsed.TotalSeconds
  Assert-True ($n1.Active -and $n2.Active) "llama.cpp active slot without n_decoded still parsed as busy"
  Assert-Eq $n1.DecodeTotal $null "llama.cpp missing n_decoded parsed as unknown, not zero"
  Assert-Eq $n2.DecodeTotal $null "llama.cpp missing n_decoded remains unknown on second poll"
  $nrate = $null
  $nrate = Update-LlamaRate $n1 $nrate $nt1
  $nrate = Update-LlamaRate $n2 $nrate $nt2
  Assert-Eq $n2.LiveTps $null "llama.cpp two polls without n_decoded produce no live tps"
  Assert-Eq $n2.MainTps $null "llama.cpp two polls without n_decoded produce no throughput value"
  Assert-True (-not $n2.Live) "llama.cpp missing n_decoded is never marked live"
  $nv = Format-LlamaView $n2 $null
  Assert-True ($nv.State -eq "generating" -and $nv.MainValue -eq "—" -and $nv.Aux1 -ne "живая оценка") "llama.cpp missing-counter view is dash, not zero"
  $savedShared = $script:LmStatsShared
  $script:LmStatsShared = @{ LmSeq = 1; LmLastTps = 265.71; LmTpsSum = 265.71; LmTpsCount = 1; LmStatsCount = 1; LmTtftSec = 0.122989; LmPromptTokens = 32; LmPredictedTokens = 380; LmTotalTokens = 412; LmTotalTimeSec = 1.549353; LmStopReason = 'maxPredictedTokensReached' }
  $lmDesc = @{ Id = "lmstudio|" + $lm1Url; Kind = "lmstudio"; Name = "LM Studio"; Url = $lm1Url; Port = $lm1Port; Pid = 0; EndpointDisplay = ("127.0.0.1:" + $lm1Port); Configured = $false; ChildUrls = @() }
  $lmSnap = Get-LmStudioSnapshot $lmDesc
  $script:LmStatsShared = $savedShared
  Assert-True ($lmSnap.Online -and $lmSnap.Loaded) "LM Studio v1 snapshot loaded for telemetry"
  Assert-True ($lmSnap.CompletedSeq -eq 1 -and [math]::Abs([double]$lmSnap.CompletedTps - 265.71) -lt 0.001) "LM Studio completed stats copied from passive official log worker state"
  Assert-True ([math]::Abs([double]$lmSnap.CompletedTtft - 0.122989) -lt 0.000001 -and $lmSnap.CompletedPredictedTokens -eq 380 -and $lmSnap.CompletedPromptTokens -eq 32) "LM Studio TTFT and token counts mapped"
  $lv = Format-LmStudioView $lmSnap @(240.0, 250.0, 265.71)
  Assert-True ($lv.MainValue -eq "265.7" -and $lv.MainUnit -eq "tok/s" -and $lv.RightLabel -eq "TTFT" -and $lv.RightValue -eq "0.123 с") "LM Studio view exposes completed rate and TTFT without pretending live rate"
  Assert-True ($lv.Aux1 -eq "последний ответ · 380 ток." -and @($lv.Hist).Count -eq 3) "LM Studio last answer metadata and completed-rate history"
  $preDesc = @{ Id = "llamacpp|" + $prefillUrl; Kind = "llamacpp"; Name = "llama.cpp"; Url = $prefillUrl; Port = $prefillPort; Pid = 0; EndpointDisplay = ("127.0.0.1:" + $prefillPort); Configured = $false; ChildUrls = @() }
  $sw.Restart()
  $pf1 = Get-LlamaSnapshot $preDesc; $pft1 = $sw.Elapsed.TotalSeconds
  Start-Sleep -Milliseconds 260
  $pf2 = Get-LlamaSnapshot $preDesc; $pft2 = $sw.Elapsed.TotalSeconds
  Assert-True ($pf1.Active -and $pf2.Active) "llama.cpp prefill slots parsed active"
  Assert-True ([double]$pf2.PromptProcessed -gt [double]$pf1.PromptProcessed) "llama.cpp processed-token counter advances during prefill"
  $prate = $null
  $prate = Update-LlamaRate $pf1 $prate $pft1
  $prate = Update-LlamaRate $pf2 $prate $pft2
  Assert-True ($null -ne $pf2.PrefillTps -and [double]$pf2.PrefillTps -gt 0) ("llama.cpp real prefill delta yields positive tok/s, got " + $pf2.PrefillTps)
  Assert-True $pf2.PrefillLive "llama.cpp prefill marked live while processed grows"
  Assert-True ($null -eq $pf2.MainTps -and -not $pf2.Live) "llama.cpp stable zero decode counter during prefill never shown as live zero tok/s"
  $pv = Format-LlamaView $pf2 $null
  Assert-True ($pv.State -eq "generating" -and $pv.MainValue -eq "—" -and $pv.RightLabel -eq "PREFILL" -and $pv.RightValue -match 'tok/s$') "llama.cpp view shows measured prefill while decode awaits real progress"

  # --- A genuinely slow endpoint is bounded; background runspace produces batches --
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $hangResult = Invoke-HttpJson ($hangUrl + "/v1/models") 180
  $sw.Stop()
  Assert-Eq $hangResult $null "slow/hanging endpoint returns null after timeout"
  Assert-True ($sw.ElapsedMilliseconds -lt 1500) ("hanging HTTP request is bounded, ms=" + $sw.ElapsedMilliseconds)
  $script:BaseUrl = $deadUrl; $script:ConfigPath = ""; $script:ApiKeyEnv = "POLYSTRATA_API_KEY"; $script:ApiKey = ""
  $script:DiscoveryEnabled = $false; $script:DiscoveryMs = 5000; $script:IntervalMs = 250; $script:SelfPath = $overlay
  $script:ExtraUrls = New-Object System.Collections.Generic.List[string]
  [void]$script:ExtraUrls.Add($ollamaUrl)
  $sw.Restart()
  Initialize-PollWorker
  Assert-True ($sw.ElapsedMilliseconds -lt 500) "starting background poller itself does not block the caller"
  $deadline = [Diagnostics.Stopwatch]::StartNew()
  while ([int]$script:PollShared.Version -lt 1 -and $deadline.Elapsed.TotalSeconds -lt 8) { Start-Sleep -Milliseconds 50 }
  Assert-True ([int]$script:PollShared.Version -ge 1) "background poller publishes a batch without UI thread polling"
  Assert-True ([string]::IsNullOrEmpty([string]$script:PollShared.Error)) ("background poller has no error: " + $script:PollShared.Error)
  $batchOk = $false
  if ($script:PollShared.Batch) {
    foreach ($s in @($script:PollShared.Batch.Snaps)) { if ($s.Kind -eq "ollama" -and $s.Online -and $s.Loaded) { $batchOk = $true } }
  }
  Assert-True $batchOk "background batch carries live Ollama adapter data"
  Assert-True ($null -eq $env:OVERLAY_LIBRARY_ONLY) "background runspace restores library-only environment flag"
  Stop-PollWorker
  $stopWait = [Diagnostics.Stopwatch]::StartNew()
  while (-not $script:PollAsync.IsCompleted -and $stopWait.Elapsed.TotalSeconds -lt 2) { Start-Sleep -Milliseconds 40 }
  Assert-True $script:PollAsync.IsCompleted "background poller stops cleanly"
} finally {
  if (Get-Command Stop-PollWorker -ErrorAction SilentlyContinue) { try { Stop-PollWorker } catch { } }
  foreach ($p in $script:Mocks) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
  if ($null -eq $oldKey) { Remove-Item Env:POLYSTRATA_API_KEY -ErrorAction SilentlyContinue } else { $env:POLYSTRATA_API_KEY = $oldKey }
  if ($null -eq $oldConfig) { Remove-Item Env:POLYSTRATA_CONFIG -ErrorAction SilentlyContinue } else { $env:POLYSTRATA_CONFIG = $oldConfig }
  if ($null -eq $oldExtra) { Remove-Item Env:OVERLAY_EXTRA_ENDPOINTS -ErrorAction SilentlyContinue } else { $env:OVERLAY_EXTRA_ENDPOINTS = $oldExtra }
  if ($null -eq $oldLib) { Remove-Item Env:OVERLAY_LIBRARY_ONLY -ErrorAction SilentlyContinue } else { $env:OVERLAY_LIBRARY_ONLY = $oldLib }
  if ($null -eq $oldMockKey) { Remove-Item Env:MOCK_API_KEY -ErrorAction SilentlyContinue } else { $env:MOCK_API_KEY = $oldMockKey }
}
if ($script:Failures.Count -gt 0) {
  Write-Output ("UNIVERSAL FAIL: " + $script:Failures.Count + " of " + $script:Checks + " assertions failed.")
  exit 1
}
Write-Output ("UNIVERSAL PASS: " + $script:Checks + " assertions, 0 failed.")
exit 0
