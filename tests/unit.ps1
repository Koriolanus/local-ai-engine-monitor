# Pure/headless unit tests for strata-overlay.ps1 under Windows PowerShell 5.1.
# No network services are required: adapters' real HTTP paths are covered by universal.ps1.
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$overlay = Join-Path $repo "strata-overlay.ps1"
$oldLib = $env:OVERLAY_LIBRARY_ONLY
$oldInterval = $env:OVERLAY_INTERVAL_MS
$env:OVERLAY_LIBRARY_ONLY = "1"
. $overlay
if ($null -eq $oldLib) { Remove-Item Env:OVERLAY_LIBRARY_ONLY -ErrorAction SilentlyContinue } else { $env:OVERLAY_LIBRARY_ONLY = $oldLib }
$script:Checks = 0
$script:Failures = New-Object System.Collections.ArrayList
function Assert-True($cond, [string]$msg) {
  $script:Checks++
  if (-not $cond) { [void]$script:Failures.Add($msg); Write-Output ("FAIL: " + $msg) }
}
function Assert-Eq($actual, $expected, [string]$msg) {
  Assert-True ($actual -ceq $expected) ($msg + " — expected [" + $expected + "], actual [" + $actual + "]")
}
function Assert-Match($actual, [string]$pattern, [string]$msg) {
  Assert-True ([string]$actual -match $pattern) ($msg + " — /" + $pattern + "/ not found in [" + $actual + "]")
}
function Assert-Near([double]$actual, [double]$expected, [double]$eps, [string]$msg) {
  Assert-True ([math]::Abs($actual - $expected) -le $eps) ($msg + " — expected " + $expected + " ±" + $eps + ", actual " + $actual)
}
function P($name, $cmd) { return [pscustomobject]@{ Name = $name; CommandLine = $cmd } }
function DetailText($view) { return ((@($view.Details) | Where-Object { -not $_.Rule } | ForEach-Object { $_.Text }) -join "`n") }

# --- scalar and wire-format helpers ------------------------------------------
Assert-Eq @(Get-List $null).Count 0 "Get-List null is empty"
Assert-Eq @(Get-List ([pscustomobject]@{ a = 1 })).Count 1 "Get-List single object"
Assert-Eq @(Get-List @(1, 2, 3)).Count 3 "Get-List array"
Assert-Eq (Get-Field @{ x = 5 } "x") 5 "Get-Field hashtable"
Assert-Eq (Get-Field ([pscustomobject]@{ x = "yes" }) "x") "yes" "Get-Field PSCustomObject"
Assert-Eq (Get-Field $null "x") $null "Get-Field null"
Assert-Eq (Get-ShortModelName 'C:\models\Qwen3-8B-Q4_K_M.gguf') 'Qwen3-8B-Q4_K_M' "model basename"
Assert-Eq (Get-ShortModelName 'C:\blobs\sha256-06507c7b42688469c4e7298b0a1e16deff06') 'sha256-06507c7b4268…' "blob shortened"
$net = @(
  '  TCP    127.0.0.1:11434     0.0.0.0:0              LISTENING       39720',
  '  TCP    0.0.0.0:8189        0.0.0.0:0              LISTENING       76688',
  '  TCP    [::]:11434           [::]:0                 LISTENING       39720',
  '  TCP    192.168.1.50:8000    0.0.0.0:0              LISTENING       1234',
  '  TCP    127.0.0.1:5000       0.0.0.0:0              LISTENING       0',
  '  UDP    127.0.0.1:9999       *:*                                    123'
)
$parsed = @(ConvertFrom-NetstatLines $net)
Assert-Eq $parsed.Count 3 "netstat parser keeps only local positive-PID TCP listeners"
Assert-Eq (@($parsed | Where-Object { $_.Port -eq 11434 }).Count) 2 "IPv4+IPv6 loopback listeners parsed"
Assert-Eq (@($parsed | Where-Object { $_.Port -eq 8189 })[0].UrlHost) '127.0.0.1' "wildcard listener uses loopback URL"

# --- process signatures -------------------------------------------------------
$c = Get-ProcessClassification (P 'ollama.exe' 'C:\Ollama\ollama.exe serve')
Assert-Eq $c.Hint 'ollama' "ollama serve hint"; Assert-True (-not $c.ProcessOnly) "ollama serve is API candidate"
$c = Get-ProcessClassification (P 'ollama.exe' 'ollama.exe run qwen3')
Assert-True ($c.ProcessOnly -and $c.Hint -eq 'ollama-cli') "ollama CLI is process-only"
$c = Get-ProcessClassification (P 'llama-server.exe' 'llama-server.exe --model x.gguf --port 54078')
Assert-Eq $c.Hint 'llamacpp' "llama-server hint"
$c = Get-ProcessClassification (P 'llama-cli.exe' 'llama-cli.exe -m x.gguf')
Assert-True ($c.ProcessOnly -and $c.Label -eq 'llama.cpp CLI') "llama-cli is process-only"
$c = Get-ProcessClassification (P 'strata-poly.exe' 'strata-poly.exe --model x')
Assert-True ($c.ProcessOnly -and $c.Label -eq 'PolyStrata engine') "PolyStrata engine child is process-only"
$c = Get-ProcessClassification (P 'python.exe' '"C:\Apps\ComfyUI\env\python.exe" C:\Apps\ComfyUI\main.py --port 8189')
Assert-Eq $c.Hint 'comfyui' "ComfyUI python classification"
$c = Get-ProcessClassification (P 'python.exe' 'python -m vllm.entrypoints.openai.api_server --model x')
Assert-True ($c.Label -eq 'vLLM' -and $c.Hint -eq 'openai') "vLLM module classification"
$c = Get-ProcessClassification (P 'python.exe' 'python -m sglang.launch_server --model x')
Assert-True ($c.Label -eq 'SGLang' -and $c.Hint -eq 'openai') "SGLang module classification"
$c = Get-ProcessClassification (P 'python.exe' '"C:\Apps\PolyStrata\terminal\serve\server.py" --port 8080')
Assert-Eq $c.Hint 'polystrata' "PolyStrata server classification"
Assert-Eq (Get-ProcessClassification (P 'python.exe' 'python C:\Temp\me\hermes_link.py status')) $null "unrelated python ignored"
Assert-Eq (Get-ProcessClassification (P 'node.exe' 'node brain.js search test')) $null "unrelated node ignored"
$c = Get-ProcessClassification (P 'LM Studio.exe' 'LM Studio.exe')
Assert-Eq $c.Hint 'lmstudio' "LM Studio classification"
$c = Get-ProcessClassification (P 'koboldcpp.exe' 'koboldcpp.exe --model x')
Assert-True ($c.Label -eq 'KoboldCpp' -and $c.Hint -eq 'openai') "KoboldCpp classification"

# --- auto selection, pinning and expiry of a pin ------------------------------
$snaps = @(
  @{ Id = 'ollama:a'; Kind = 'ollama'; Name = 'Ollama'; Online = $true; Active = $false; Loaded = $true; Busy = 0.0 },
  @{ Id = 'comfyui:b'; Kind = 'comfyui'; Name = 'ComfyUI'; Online = $true; Active = $false; Loaded = $false; Busy = 0.0 },
  @{ Id = 'polystrata:c'; Kind = 'polystrata'; Name = 'PolyStrata'; Online = $false; Active = $false; Loaded = $false; Busy = 0.0 }
)
Assert-Eq (Select-EngineId $snaps '' @{} 100.0) 'ollama:a' "loaded engine wins over idle"
Assert-Eq (Select-EngineId $snaps 'comfyui:b' @{} 100.0) 'comfyui:b' "manual pin overrides auto"
Assert-Eq (Select-EngineId $snaps 'missing' @{} 100.0) 'ollama:a' "missing pin falls back to auto"
$snaps[1].Active = $true; $snaps[1].Busy = 100.0
Assert-Eq (Select-EngineId $snaps '' @{ 'ollama:a' = 99.0 } 100.0) 'comfyui:b' "active engine wins over recently active/loaded"
$snaps[0].Active = $true; $snaps[0].Busy = 100.0
Assert-Eq (Select-EngineId $snaps '' @{ 'ollama:a' = 99.0; 'comfyui:b' = 98.0 } 100.0) 'ollama:a' "busy tie broken by recency then stable key"
$snaps[0].Active = $false; $snaps[0].Busy = 0.0; $snaps[1].Active = $false; $snaps[1].Busy = 0.0
Assert-Eq (Select-EngineId $snaps '' @{ 'comfyui:b' = 95.0 } 100.0) 'comfyui:b' "recently active engine stays selected after finishing"
Assert-Eq (Select-EngineId $snaps '' @{ 'comfyui:b' = 60.0 } 100.0) 'ollama:a' "recency window expires back to loaded"
Assert-Eq (Select-EngineId @($snaps[2]) '' @{} 100.0) '' "offline engines are never auto-selected"
Assert-Eq (Find-EngineByRequest 'ollama' @($snaps[0], $snaps[1])) 'ollama:a' "requested engine matches kind/id"
Assert-Eq (Find-EngineByRequest 'nope' @($snaps[0])) '' "unknown requested engine is not silently substituted"

# --- PolyStrata formatting keeps v1 fields ------------------------------------
$poly = @{
  Id = 'polystrata|http://127.0.0.1:18080'; Kind = 'polystrata'; Name = 'PolyStrata'; Online = $true; Active = $true; Loaded = $true; Busy = 1000.0
  Model = 'qwen4-35b-a3b-test'; Version = '0.0.0-mock'; Ctx = 500000; State = 'generating'; Phase = 'answering'; IsGen = $true; Queued = 0
  MainTps = 93.7; Live = $true; MeanTps = 74.9; LastTps = 82.2; Prefill = 91.7
  Prompt = 2401; Reused = 2282; Gen = 2234; MaxTok = 16000; Elapsed = 31.5
  ExpertSlots = 2317; CacheMib = 3693; VramFree = 0; Reserve = 256; DraftAcc = 61453; DraftOff = 76516; LastDraftAcc = 58; LastDraftOff = 73
  GpuUtil = 91; GpuTemp = 59; GpuPower = 163; MemUsed = 7.1GB; MemTotal = 8.0GB; Cpu = 71; RamUsed = 27.1GB; RamTotal = 31.9GB; Uptime = 52020
  TotReq = 47; TotOut = 103208; TotIn = 617400; Hist = @(40.0, 55.0, 70.0, 80.0, 93.7, 91.0, 88.0, 93.7); SupportsTps = $true
}
$v = Format-PolyView $poly $null
Assert-Eq $v.Kind 'polystrata' "Poly kind"; Assert-Eq $v.State 'generating · answering' "Poly state/phase"; Assert-Eq $v.Dot 'green' "Poly dot"
Assert-Eq $v.MainValue '93.7' "Poly live speed"; Assert-Eq $v.RightValue '91.7 tok/s' "Poly prefill"
$pt = DetailText $v
Assert-Match $pt 'промпт 2 401 · кэш 2 282 \(95%\)' "Poly prompt cache"
Assert-Match $pt 'эксперты 2 317 в VRAM · кэш 3 693 МиБ · своб\. 0 МиБ · рез\. 256' "Poly experts/reserve"
Assert-Match $pt 'драфты 61 453/76 516 \(80%\) · посл\. 79% · очередь 0' "Poly draft totals and last"
Assert-Match $pt 'GPU 91% · 59°C · 163 Вт · VRAM 7.1/8.0 ГиБ' "Poly GPU telemetry"
Assert-Match $pt 'CPU 71% · RAM 27.1/31.9 ГиБ · аптайм 14ч 27м' "Poly CPU/RAM"
Assert-Match $pt 'итого 47 запр\. · выдано 103 208 ток\. · вход 617 400 ток\.' "Poly totals"
Assert-Eq @($v.Hist).Count 8 "Poly history preserved"

# --- Ollama view: daemon facts only, runner enrichment is explicit ------------
$o = @{
  Id = 'ollama|http://127.0.0.1:11434'; Kind = 'ollama'; Name = 'Ollama'; Online = $true; Active = $false; Loaded = $true; Busy = 0.0
  SupportsTps = $false; RunnerObserved = $false; Version = '0.34.2-mock'; EndpointDisplay = '127.0.0.1:11434'; Pid = 39720
  Models = @(@{ Name = 'qwen3-embedding:0.6b'; Vram = 2370652077; Context = 4096; Expires = '2099-12-25T23:59:00+03:00'; Family = 'qwen3'; Params = '595.78M'; Quant = 'Q8_0' })
}
$v = Format-OllamaView $o
Assert-Eq $v.State 'загружена' "Ollama loaded state"; Assert-Eq $v.Dot 'blue' "Ollama loaded dot"; Assert-Eq $v.MainValue '2.2' "Ollama footprint"; Assert-Eq $v.MainUnit 'ГиБ VRAM' "Ollama footprint unit"
Assert-Eq $v.Aux1 'qwen3-embedding:0.6b' "Ollama model name"; Assert-Eq $v.RightValue '1' "Ollama model count"
$ot = DetailText $v
Assert-Match $ot 'VRAM 2\.2 ГиБ · контекст 4 096 ток\. · до ' "Ollama residency/context/expiry"
Assert-Match $ot 'API Ollama их не отдаёт' "Ollama does not invent tps without runner"
$o.Active = $true; $o.SupportsTps = $true; $o.RunnerObserved = $true; $o.MainTps = 42.5; $o.Live = $true; $o.MeanTps = 41.0; $o.LiveTps = 42.5
$v = Format-OllamaView $o
Assert-Eq $v.State 'generating' "Ollama runner active state"; Assert-Eq $v.Dot 'green' "Ollama runner active dot"; Assert-Eq $v.MainValue '42.5' "Ollama runner live tps"; Assert-Eq $v.MainUnit 'tok/s' "Ollama tps unit"
$ot = DetailText $v
Assert-Match $ot 'runner /slots' "Ollama runner source disclosed"
Assert-Match $ot 'оценка по /slots дочернего llama-server' "Ollama tps derivation disclosed"
$o.Active = $false; $o.Models = @(); $o.Loaded = $false; $o.SupportsTps = $false; $o.RunnerObserved = $false; $o.MainTps = $null
$v = Format-OllamaView $o
Assert-Eq $v.State 'idle' "Ollama empty resident list is idle"; Assert-Eq $v.MainValue '0' "Ollama zero loaded"; Assert-Eq $v.Dot 'slate' "Ollama idle dot"
$o = @{
  Id = 'ollama|http://127.0.0.1:11434'; Kind = 'ollama'; Name = 'Ollama'; Online = $true; Active = $false; Loaded = $false; Busy = 0.0
  SupportsTps = $false; RunnerObserved = $false; PsKnown = $false; Version = '0.34.2-mock'; EndpointDisplay = '127.0.0.1:11434'; Pid = 39720; Models = @()
}
$v = Format-OllamaView $o
Assert-Eq $v.State 'нет данных' "Ollama failed /api/ps is unknown, not idle"; Assert-Eq $v.Dot 'amber' "Ollama unknown residency uses amber"; Assert-Eq $v.MainValue '—' "Ollama unknown residency does not show zero"; Assert-Eq $v.RightValue '—' "Ollama unknown model count is dash"; Assert-Eq $v.Aux1 'список моделей недоступен' "Ollama unknown residency explains itself"
$ot = DetailText $v
Assert-Match $ot '/api/ps не вернул список моделей' "Ollama failed residency probe disclosed"
Assert-Match $ot 'резидентность неизвестна' "Ollama does not report failed lookup as confirmed empty"
Assert-True ($ot -notmatch 'модель сейчас не загружена') "Ollama never claims empty residency when /api/ps failed"

# --- ComfyUI view -------------------------------------------------------------
$comfy = @{
  Id = 'comfyui|http://127.0.0.1:8189'; Kind = 'comfyui'; Name = 'ComfyUI'; Online = $true; Active = $true; Loaded = $false; Busy = 102.0; SupportsTps = $false
  Version = '0.48.0-mock'; EndpointDisplay = '127.0.0.1:8189'; Pid = 76688; QueueKnown = $true; Running = 1; Pending = 2
  Devices = @(@{ Name = 'cuda:0 NVIDIA GeForce RTX 3070 : cudaMallocAsync'; VramTotal = 8.0GB; VramFree = 6.9GB })
  RamTotal = 31.9GB; RamFree = 18.5GB; Torch = '2.14.1+cu126'; Python = '3.11.18'
}
$v = Format-ComfyView $comfy
Assert-Eq $v.State 'выполняет 1' "Comfy running state"; Assert-Eq $v.Dot 'green' "Comfy running dot"; Assert-Eq $v.MainValue '1' "Comfy running count"; Assert-Eq $v.RightValue '2' "Comfy pending count"
Assert-Eq $v.Aux1 'NVIDIA GeForce RTX 3070' "Comfy friendly GPU name"; Assert-Match $v.Aux2 'VRAM 1\.1 / 8\.0 ГиБ' "Comfy VRAM budget"
$ct = DetailText $v
Assert-Match $ct 'очередь: выполняется 1 · ожидает 2' "Comfy queue line"
Assert-Match $ct 'PyTorch 2\.14\.1\+cu126' "Comfy torch version"
Assert-Match $ct 'RAM 13\.4 / 31\.9 ГиБ' "Comfy RAM used"
$comfy.QueueKnown = $false; $comfy.Running = $null; $comfy.Pending = $null; $comfy.Active = $false
$v = Format-ComfyView $comfy
Assert-Eq $v.State 'отвечает' "Comfy stats-only state"; Assert-Eq $v.MainValue '—' "Comfy missing queue not invented"; Assert-Match (DetailText $v) '/queue не ответил' "Comfy missing queue disclosed"
$comfy.QueueKnown = $false; $comfy.Running = 0; $comfy.Pending = 0; $comfy.Active = $false
$v = Format-ComfyView $comfy
Assert-Eq $v.State 'отвечает' "Comfy incomplete queue payload is not confirmed idle"; Assert-Eq $v.Dot 'blue' "Comfy incomplete queue stays reachable"; Assert-Eq $v.MainValue '—' "Comfy incomplete queue hero dash"; Assert-Eq $v.RightValue '—' "Comfy incomplete queue pending dash"
Assert-Match (DetailText $v) 'очередь недоступна' "Comfy incomplete queue disclosed as unavailable"

# --- llama.cpp rate derivation and honesty ------------------------------------
function MakeLlama([double]$decoded, [bool]$active = $true) {
  return @{ Kind = 'llamacpp'; SupportsTps = $true; Active = $active; DecodeTotal = $decoded; MainTps = $null; Live = $false; LiveTps = $null; MeanTps = $null; LastTps = $null }
}
$st = $null
$l = MakeLlama 100
$st = Update-LlamaRate $l $st 10.0
Assert-Eq $l.MainTps $null "llama first active poll has no rate yet"; Assert-Eq $st.PrevN 100 "llama baseline stored"
$l = MakeLlama 125
$st = Update-LlamaRate $l $st 11.0
Assert-Near $l.LiveTps 25.0 0.001 "llama delta 25 tokens/1s"; Assert-Near $l.MainTps 25.0 0.001 "llama live main"; Assert-Eq $l.Live $true "llama marked live"
Assert-Near $l.MeanTps 25.0 0.001 "llama mean first sample"
$l = MakeLlama 150
$st = Update-LlamaRate $l $st 12.0
Assert-Near $l.MeanTps 25.0 0.001 "llama mean two samples"
$l = MakeLlama 150
$st = Update-LlamaRate $l $st 13.0
Assert-Eq $l.Live $false "llama zero-delta poll is not sold as live throughput"; Assert-Near $l.MainTps 25.0 0.001 "llama zero delta holds last measured rate"; Assert-Near $l.MeanTps 25.0 0.001 "llama zero delta not averaged in"
$l = MakeLlama 100
$st = Update-LlamaRate $l $st 14.0
Assert-Eq $l.LiveTps $null "llama reset counter does not create negative rate"; Assert-Eq $st.PrevN 100 "llama baseline reset to new task"
$l = MakeLlama 120
$st = Update-LlamaRate $l $st 15.0
Assert-Near $l.LiveTps 20.0 0.001 "llama new task measured from fresh baseline"; Assert-Near $l.MeanTps 23.3333333 0.001 "llama mean skips invalid/reset samples"
$l = MakeLlama 120 $false
$st = Update-LlamaRate $l $st 16.0
Assert-Eq $l.Live $false "llama idle not marked live"; Assert-Near $l.MainTps 20.0 0.001 "llama idle shows last measured rate"; Assert-Eq $st.PrevN $null "llama baseline cleared on idle"
$l = MakeLlama 145 $true
$st = Update-LlamaRate $l $st 17.0
Assert-Eq $l.LiveTps $null "llama first poll of new request has no rate"; Assert-Near $l.MainTps 20.0 0.001 "llama new request holds last answer during first poll"
$l = MakeLlama 170 $true
$st = Update-LlamaRate $l $st 18.0
Assert-Near $l.LiveTps 25.0 0.001 "llama new request rate works after baseline"
# Prefill rate is independent from decode and requires processed-token progress.
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = 0; $pst = $null
$pst = Update-LlamaRate $p $pst 10.0
Assert-Eq $p.PrefillTps $null "prefill first active poll has no rate"; Assert-Eq $pst.PrevProc 0 "prefill baseline stored"
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = 128
$pst = Update-LlamaRate $p $pst 10.5
Assert-Near $p.PrefillTps 256.0 0.001 "prefill delta 128 processed/0.5s"; Assert-Eq $p.PrefillLive $true "prefill marked live while processed grows"; Assert-Eq $p.MainTps $null "prefill alone does not invent decode tok/s"; Assert-Eq $p.Live $false "prefill alone is not marked decode-live"
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = 128
$pst = Update-LlamaRate $p $pst 11.0
Assert-Eq $p.PrefillLive $false "frozen processed during decode has no live prefill claim"; Assert-Near $p.PrefillTps 256.0 0.001 "last measured prefill retained"
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = 64
$pst = Update-LlamaRate $p $pst 11.5
Assert-Near $p.PrefillTps 256.0 0.001 "processed reset does not create negative prefill"; Assert-Eq $pst.PrevProc 64 "prefill baseline reset"
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = 96
$pst = Update-LlamaRate $p $pst 12.0
Assert-Near $p.PrefillTps 64.0 0.001 "prefill measured from fresh baseline"
$p = MakeLlama 0 $true; $p.DecodeTotal = $null; $p.PromptProcessed = $null
$pst = $null; $pst = Update-LlamaRate $p $pst 1.0
Assert-Eq $p.PrefillTps $null "missing processed counter never fabricates prefill"
$o = @{ Kind = 'ollama'; SupportsTps = $true; Active = $true; DecodeTotal = 10.0; MainTps = $null; Live = $false; LiveTps = $null; MeanTps = $null; LastTps = $null }
$ost = $null; $ost = Update-LlamaRate $o $ost 1.0
$o = @{ Kind = 'ollama'; SupportsTps = $true; Active = $true; DecodeTotal = 30.0; MainTps = $null; Live = $false; LiveTps = $null; MeanTps = $null; LastTps = $null }
$ost = Update-LlamaRate $o $ost 2.0
Assert-Near $o.LiveTps 20.0 0.001 "Ollama runner slots delta rate"
$o = @{ Kind = 'ollama'; SupportsTps = $false; Active = $true; DecodeTotal = 50.0; MainTps = $null; Live = $false; LiveTps = $null; MeanTps = $null; LastTps = $null }
$ost = $null; $ost = Update-LlamaRate $o $ost 1.0
Assert-Eq $o.MainTps $null "Ollama without runner never fabricates rate"
$l = MakeLlama 0 $true; $l.DecodeTotal = $null
$st = $null; $st = Update-LlamaRate $l $st 1.0
Assert-Eq $l.LiveTps $null "llama missing n_decoded has no live tps"; Assert-Eq $l.MainTps $null "llama missing n_decoded has no rate"; Assert-Eq $l.Live $false "llama missing n_decoded is not marked live"
$l = MakeLlama 0 $true; $l.DecodeTotal = $null; $st = Update-LlamaRate $l $st 2.0
Assert-Eq $l.Live $false "llama missing n_decoded stays non-live on repeat poll"; Assert-Eq $l.MainTps $null "llama missing n_decoded still no fabricated zero after two polls"
$llamaSnap = @{
  Id = 'llamacpp|http://127.0.0.1:54078'; Kind = 'llamacpp'; Name = 'llama.cpp'; Online = $true; Active = $true; Loaded = $true; Busy = 100.0; SupportsTps = $true
  ModelName = 'Qwen3-Demo-Q4_K_M'; Quant = 'Q4_K_M'; Ctx = 8192; SlotsKnown = $true; TotalSlots = 2; BusyCount = 1; DecodeTotal = 256.0
  PromptTokens = 512; PromptProcessed = 512; PromptCache = 256; MainTps = 25.0; Live = $true; MeanTps = 25.0; Pid = 54078; EndpointDisplay = '127.0.0.1:54078'
}
$v = Format-LlamaView $llamaSnap @(25.0, 24.0)
Assert-Eq $v.Name 'llama.cpp' "llama view name"; Assert-Eq $v.State 'generating' "llama view state"; Assert-Eq $v.MainValue '25.0' "llama view speed"; Assert-Eq $v.RightLabel 'PREFILL' "llama right panel is prefill"; Assert-Eq $v.RightValue '—' "llama prefill dash until measured"
$llamaSnap.PrefillTps = 412.4
$v = Format-LlamaView $llamaSnap @(25.0, 24.0)
Assert-Eq $v.RightValue '412 tok/s' "llama measured prefill shown like PolyStrata"
$llamaSnap.PrefillTps = $null
Assert-Eq @($v.Hist).Count 2 "llama spark gets measured history only"
$lt = DetailText $v
Assert-Match $lt 'контекст 8 192 ток\. · слотов 2 · занято 1' "llama context/slots"
Assert-Match $lt 'промпт 512 ток\. · обработано 512 · кэш 256' "llama prompt progress"
Assert-Match $lt 'сгенерировано 256 ток\.' "llama decoded progress"
Assert-Match $lt 'оценка по приросту n_decoded' "llama rate method disclosed"
$llamaSnap.MainTps = $null; $llamaSnap.Live = $false; $llamaSnap.MeanTps = $null; $llamaSnap.Active = $false
$v = Format-LlamaView $llamaSnap $null
Assert-Eq $v.MainValue '—' "llama no measurement shows dash"; Assert-Eq $v.Aux1 'ожидание запроса' "llama idle first-sample hint"; Assert-Eq $v.Hist $null "llama no spark without samples"
$llamaSnap.Active = $true; $llamaSnap.DecodeTotal = $null; $llamaSnap.PromptTokens = 123; $llamaSnap.PromptProcessed = 123; $llamaSnap.PromptCache = 0
$v = Format-LlamaView $llamaSnap $null
Assert-Eq $v.State 'generating' "llama busy slot still shown without counters"; Assert-Eq $v.MainValue '—' "llama busy without n_decoded has dash speed"; Assert-True ($v.Aux1 -ne 'живая оценка') "llama busy without counters is not called live estimate"
Assert-Match (DetailText $v) 'сгенерировано — ток\.' "llama missing counter shown as dash, not zero"
Assert-True ((DetailText $v) -notmatch 'сгенерировано 0 ток\.') "llama missing counter never rendered as zero"

# --- LM Studio v1 normalized view, generic OpenAI, process and offline --------
$lm = @{
  Id = 'lmstudio|http://127.0.0.1:1234'; Kind = 'lmstudio'; Name = 'LM Studio'; Online = $true; Active = $false; Loaded = $true; Busy = 0.0; SupportsTps = $false
  EndpointDisplay = '127.0.0.1:1234'; Pid = 4321; StateKnown = $true; LoadedCount = 1; TotalCount = 2
  Models = @(
    @{ Id = 'Qwen3 8B Instruct'; State = 'loaded'; Arch = 'qwen3'; Quant = 'Q4_K_M'; MaxCtx = 32768; LoadedCtx = 8192; Instances = 1 },
    @{ Id = 'Embed Small'; State = 'not-loaded'; Arch = 'bert'; Quant = 'Q8_0'; MaxCtx = 512; LoadedCtx = $null; Instances = 0 }
  )
}
$v = Format-LmStudioView $lm $null
Assert-Eq $v.Name 'LM Studio' "LM Studio title"; Assert-Eq $v.State 'загружена' "LM Studio loaded state"; Assert-Eq $v.MainValue '1' "LM Studio loaded count"; Assert-Eq $v.RightValue '2' "LM Studio catalog count"; Assert-Eq $v.Aux1 'Qwen3 8B Instruct' "LM Studio loaded model"; Assert-Match $v.Aux2 'qwen3 · Q4_K_M · ctx 8\.2k' "LM Studio loaded metadata"
Assert-Match (DetailText $v) 'Embed Small — not-loaded' "LM Studio unloaded model visible without pretending active"
$lmCli = $lm.Clone()
$lmCli.Active = $true; $lmCli.CliObserved = $true; $lmCli.CliStatus = 'generating'; $lmCli.CliQueued = 0
$lmCli.CompletedSeq = 1; $lmCli.CompletedTps = 265.71; $lmCli.CompletedMeanTps = 265.71; $lmCli.CompletedTtft = 0.122989
$lmCli.CompletedPredictedTokens = 380; $lmCli.CompletedPromptTokens = 32; $lmCli.CompletedTotalTokens = 412; $lmCli.CompletedTotalTime = 1.549353; $lmCli.CompletedCount = 1
$v = Format-LmStudioView $lmCli @(240.0, 250.0, 265.71)
Assert-Eq $v.State 'generating' "LM Studio official CLI phase generating"; Assert-Eq $v.Dot 'green' "LM Studio generating dot"; Assert-Eq $v.MainValue '265.7' "LM Studio completed rate shown during next generation"; Assert-Eq $v.MainUnit 'tok/s' "LM Studio rate unit"; Assert-Eq $v.Aux1 'прошлый ответ · 380 ток.' "LM Studio active rate clearly labelled previous answer"; Assert-Match $v.Aux2 'среднее 265\.7 tok/s' "LM Studio mean completed rate"; Assert-Eq $v.RightLabel 'TTFT' "LM Studio TTFT panel"; Assert-Eq $v.RightValue '0.123 с' "LM Studio TTFT formatted"; Assert-Eq @($v.Hist).Count 3 "LM Studio completed-rate history"
$lmt = DetailText $v
Assert-Match $lmt 'прошлый ответ: 265\.7 tok/s · 380 ток\. · за 1\.55 с' "LM Studio completed decode stats"
Assert-Match $lmt 'TTFT 0\.123 с · вход 32 ток\. · всего 412 ток\.' "LM Studio TTFT and token usage"
Assert-Match $lmt 'lms ps: generating · очередь 0' "LM Studio live phase and queue from official CLI"
Assert-Match $lmt 'живой tok/s официальный API LM Studio не отдаёт' "LM Studio live rate limitation disclosed"
Assert-Match $lmt 'lms ps --json' "LM Studio CLI phase source disclosed"; Assert-Match $lmt 'lms log stream --stats --json' "LM Studio CLI stats source disclosed"
$lmCli.Active = $false; $lmCli.CliStatus = 'idle'
$v = Format-LmStudioView $lmCli $null
Assert-Eq $v.State 'загружена' "LM Studio idle after generation remains loaded"; Assert-Eq $v.MainValue '265.7' "LM Studio last completed rate shown when idle"; Assert-Eq $v.Aux1 'последний ответ · 380 ток.' "LM Studio idle rate labelled last answer"; Assert-Match (DetailText $v) 'последний ответ: 265\.7 tok/s' "LM Studio idle details label completed stats"
$lmCli.Active = $true; $lmCli.CliStatus = 'processingPrompt'; $lmCli.CompletedSeq = 0; $lmCli.CompletedTps = $null; $lmCli.CompletedMeanTps = $null; $lmCli.CompletedTtft = $null; $lmCli.CompletedPredictedTokens = $null; $lmCli.CompletedPromptTokens = $null; $lmCli.CompletedTotalTokens = $null; $lmCli.CompletedTotalTime = $null
$v = Format-LmStudioView $lmCli $null
Assert-Eq $v.State 'читает промпт' "LM Studio processingPrompt phase mapped"; Assert-Eq $v.Dot 'green' "LM Studio prompt processing active"; Assert-Eq $v.MainValue '—' "LM Studio no completed stats has dash speed"; Assert-Eq $v.Aux1 'живой tok/s официальный API не отдаёт' "LM Studio no invented live rate"; Assert-Eq $v.RightLabel 'TTFT'; Assert-Eq $v.RightValue '—' "LM Studio missing TTFT dash"

# Official LM Studio stats are optional per answer: a short second answer without
# tokensPerSecond must not inherit the first answer's speed or duplicate history.
$ls = @{ LmSeq = 0; LmLastTps = $null; LmTpsSum = 0.0; LmTpsCount = 0; LmStatsCount = 0; LmTtftSec = $null; LmPromptTokens = $null; LmPredictedTokens = $null; LmTotalTokens = $null; LmTotalTimeSec = $null; LmStopReason = '' }
$ev1 = @{ timestamp = 't1'; data = @{ type = 'llm.prediction.output'; output = 'SENTINEL_OUTPUT_MUST_NOT_PERSIST'; stats = @{ tokensPerSecond = 111.1; timeToFirstTokenSec = 0.111; totalTimeSec = 1.0; promptTokensCount = 20; predictedTokensCount = 100; totalTokensCount = 120; stopReason = 'eosFound' } } } | ConvertTo-Json -Depth 8 -Compress
$ev2 = @{ timestamp = 't2'; data = @{ type = 'llm.prediction.output'; output = 'SENTINEL_OUTPUT_MUST_NOT_PERSIST_2'; stats = @{ timeToFirstTokenSec = 0.222; totalTimeSec = 0.35; promptTokensCount = 5; predictedTokensCount = 3; totalTokensCount = 8; stopReason = 'maxPredictedTokensReached' } } } | ConvertTo-Json -Depth 8 -Compress
Update-LmLogState $ls $ev1
Assert-True ($ls.LmSeq -eq 1 -and [math]::Abs([double]$ls.LmLastTps - 111.1) -lt 0.001 -and $ls.LmTpsCount -eq 1 -and $ls.LmPredictedTokens -eq 100) "LM log parser captures first measured stats"
Update-LmLogState $ls $ev2
Assert-True ($ls.LmSeq -eq 2 -and $ls.LmStatsCount -eq 2) "LM log parser counts optional-rate answer as a new completion"
Assert-Eq $ls.LmLastTps $null "LM answer without tokensPerSecond clears previous last rate"
Assert-True ($ls.LmTpsCount -eq 1 -and [math]::Abs([double]$ls.LmTpsSum - 111.1) -lt 0.001) "LM optional-rate answer not added to mean denominator"
Assert-True ($ls.LmPredictedTokens -eq 3 -and [math]::Abs([double]$ls.LmTtftSec - 0.222) -lt 0.001) "LM second answer keeps its own tokens and TTFT"
$stateDump = (($ls.Values | ForEach-Object { [string]$_ }) -join ' ')
Assert-True ($stateDump -notmatch 'SENTINEL_OUTPUT_MUST_NOT_PERSIST') "LM log parser never stores generated output text"
$lmShort = $lm.Clone()
$lmShort.CliObserved = $true; $lmShort.CliStatus = 'idle'; $lmShort.Active = $false; $lmShort.CompletedSeq = 2; $lmShort.CompletedTps = $ls.LmLastTps
$lmShort.CompletedMeanTps = [double]$ls.LmTpsSum / [double]$ls.LmTpsCount; $lmShort.CompletedTtft = $ls.LmTtftSec; $lmShort.CompletedPredictedTokens = $ls.LmPredictedTokens; $lmShort.CompletedPromptTokens = $ls.LmPromptTokens; $lmShort.CompletedTotalTokens = $ls.LmTotalTokens; $lmShort.CompletedTotalTime = $ls.LmTotalTimeSec
$v = Format-LmStudioView $lmShort $null
Assert-Eq $v.MainValue '—' "LM short answer without rate shows dash, not stale speed"; Assert-Eq $v.MainUnit 'tok/s' "LM short answer keeps speed field"; Assert-Eq $v.Aux1 'последний ответ · 3 ток. (tok/s не передан)' "LM short answer explains omitted rate"; Assert-Eq $v.RightValue '0.222 с' "LM short answer still shows its TTFT"
$st = DetailText $v
Assert-Match $st 'последний ответ: 3 ток\. · за 0\.35 с' "LM short answer details use its own token/time counts"
Assert-True ($st -notmatch '111\.1 tok/s · 3 ток') "LM short answer never pairs prior speed with new token count"
Assert-Match $st 'среднее по завершённым ответам: 111\.1 tok/s' "LM mean remains over measured-rate answers only"
$ev3 = '{"timestamp":"t3","data":{"type":"llm.prediction.output","output":"SENTINEL_OUTPUT_MUST_NOT_PERSIST_3","stats":{"stopReason":"eosFound"}}}'
Update-LmLogState $ls $ev3
Assert-True ($ls.LmSeq -eq 3 -and $ls.LmStatsCount -eq 3 -and $ls.LmStopReason -eq 'eosFound') "LM minimal official stats event is a distinct third completed answer"
Assert-Eq $ls.LmLastTps $null "LM minimal event has no inherited rate"
Assert-Eq $ls.LmTtftSec $null "LM minimal event clears prior TTFT"
Assert-Eq $ls.LmPromptTokens $null "LM minimal event clears prior input tokens"
Assert-Eq $ls.LmPredictedTokens $null "LM minimal event clears prior output tokens"
Assert-Eq $ls.LmTotalTokens $null "LM minimal event clears prior total tokens"
Assert-Eq $ls.LmTotalTimeSec $null "LM minimal event clears prior total time"
Assert-True ($ls.LmTpsSum -eq 111.1 -and $ls.LmTpsCount -eq 1) "LM cumulative mean inputs survive minimal event unchanged"
$stateDump3 = (($ls.Values | ForEach-Object { [string]$_ }) -join ' ')
Assert-True ($stateDump3 -notmatch 'SENTINEL_OUTPUT_MUST_NOT_PERSIST') "LM minimal event never retains generated output text"
$lmMinimal = $lmShort.Clone(); $lmMinimal.CompletedSeq = 3; $lmMinimal.CompletedTps = $ls.LmLastTps; $lmMinimal.CompletedTtft = $ls.LmTtftSec; $lmMinimal.CompletedPredictedTokens = $ls.LmPredictedTokens; $lmMinimal.CompletedPromptTokens = $ls.LmPromptTokens; $lmMinimal.CompletedTotalTokens = $ls.LmTotalTokens; $lmMinimal.CompletedTotalTime = $ls.LmTotalTimeSec
$v = Format-LmStudioView $lmMinimal $null
Assert-True ($v.MainValue -eq '—' -and $v.RightValue -eq '—' -and $v.Aux1 -eq 'последний ответ · метрики не переданы') "LM minimal official answer shows no inherited numeric fields"
$st = DetailText $v
Assert-Match $st 'последний ответ: официальный CLI не передал числовые метрики' "LM minimal event explains absent numeric metrics"
Assert-True ($st -notmatch 'TTFT 0\.1|100 ток\.|110 ток\.|за 1\.00 с|111\.1 tok/s · 100') "LM minimal event shows none of prior answer TTFT, tokens or time"
$script:Histories = @{}; $script:LmHistorySeq = @{}; $script:LastActive = @{}; $script:LlamaStates = @{}; $script:ManualId = ''
$histSnap = $lm.Clone(); $histSnap.Id = 'lmstudio|http://127.0.0.1:9'; $histSnap.CompletedSeq = 1; $histSnap.CompletedTps = 111.1; $histSnap.CompletedMeanTps = 111.1; $histSnap.CompletedPredictedTokens = 100
$null = Resolve-MonitorState @($histSnap) 100.0
$hkey = [string]$histSnap.Id
Assert-True ($script:Histories.ContainsKey($hkey) -and @($script:Histories[$hkey]).Count -eq 1) "LM measured answer appended once to completed-rate history"
$histSnap = $histSnap.Clone(); $histSnap.CompletedSeq = 2; $histSnap.CompletedTps = $null; $histSnap.CompletedPredictedTokens = 3
$null = Resolve-MonitorState @($histSnap) 101.0
Assert-True (@($script:Histories[$hkey]).Count -eq 1) "LM short answer without rate does not duplicate previous history sample"
$histSnap = $histSnap.Clone(); $histSnap.CompletedSeq = 3; $histSnap.CompletedTps = 120.0; $histSnap.CompletedPredictedTokens = 50
$null = Resolve-MonitorState @($histSnap) 102.0
Assert-True (@($script:Histories[$hkey]).Count -eq 2 -and [math]::Abs([double]$script:Histories[$hkey][1] - 120.0) -lt 0.001) "LM next measured answer appends exactly once"
$api = @{
  Id = 'openai|http://127.0.0.1:8000'; Kind = 'openai'; Name = 'vLLM'; Online = $true; Active = $false; Loaded = $false; Busy = 0.0; SupportsTps = $false
  EndpointDisplay = '127.0.0.1:8000'; Port = 8000; Pid = 0
  Models = @(@{ Id = 'mock/qwen3-8b'; Ctx = 32768 }, @{ Id = 'mock/embed-small'; Ctx = 4096 })
}
$v = Format-OpenAiView $api
Assert-Eq $v.State 'отвечает' "OpenAI-compatible reachable state"; Assert-Eq $v.MainValue '2' "OpenAI-compatible model count"; Assert-Eq $v.Aux1 'mock/qwen3-8b' "OpenAI-compatible first model"; Assert-Eq $v.RightValue '8000' "OpenAI-compatible port"
Assert-Match (DetailText $v) 'скорость, очередь и VRAM через этот API не передаются' "Generic API limits disclosed"
$pr = @{
  Id = 'process|54321'; Kind = 'process'; Name = 'llama.cpp CLI'; Online = $true; Active = $false; Loaded = $true; Busy = 0.0; SupportsTps = $false
  ExeName = 'llama-cli.exe'; Pid = 54321; Url = ''; Port = 0; EndpointDisplay = ''; WorkingSetBytes = 2.0GB; ModelHint = 'Qwen3-Demo'
}
$v = Format-ProcessView $pr
Assert-Eq $v.State 'процесс запущен' "Process fallback state"; Assert-Eq $v.MainValue '2.0' "Process working set"; Assert-Eq $v.RightValue '54321' "Process PID"; Assert-Eq $v.Aux1 'модель Qwen3-Demo' "Process command model hint"
$processText = DetailText $v
Assert-Match $processText 'API не распознан — телеметрия ограничена' "Process fallback is honest"
Assert-Match $processText 'только чтение' "Process fallback read-only source"
$off = @{ Id = 'polystrata|http://127.0.0.1:8080'; Kind = 'polystrata'; Name = 'PolyStrata'; Online = $false; EndpointDisplay = '127.0.0.1:8080' }
$v = Format-OfflineView $off
Assert-Eq $v.Dot 'red' "Offline dot"; Assert-Eq $v.State 'нет связи' "Offline state"; Assert-Eq $v.MainValue '—' "Offline no stale metric"
$v = Format-NoEnginesView
Assert-Eq $v.Name 'Движки' "Empty view title"; Assert-Eq $v.State 'не найдено' "Empty view state"; Assert-Eq $v.MainValue '0' "Empty view count"
$wrapped = Format-View $snaps[0] 1 2 $true $null
Assert-Eq $wrapped.Position '1/2' "View position chip"; Assert-Eq $wrapped.Pinned $true "View pinned marker"
Assert-Eq (Format-View $snaps[0] 1 1 $false $null).Position '' "Position hidden for single engine"
$txt = Format-SnapshotText @{ View = $v; Online = @() }
Assert-Match $txt 'Online = True' "Snapshot text keeps Online compatibility"; Assert-Match $txt 'Speed = 0' "Snapshot text keeps Speed compatibility"

# --- single-instance creation semantics --------------------------------------
$unitMutexName = "Local\EngineOverlayUnit_" + $PID + "_" + [Guid]::NewGuid().ToString("N")
$firstInstance = Enter-SingleInstance $unitMutexName
$secondInstance = Enter-SingleInstance $unitMutexName
Assert-True ($null -ne $firstInstance) "first mutex owner is admitted"
Assert-Eq $secondInstance $null "second simultaneous instance is refused"
if ($firstInstance) { try { $firstInstance.ReleaseMutex() } catch { }; try { $firstInstance.Dispose() } catch { } }

# --- HTTP guards and malformed inputs do not throw ----------------------------
$sw = [Diagnostics.Stopwatch]::StartNew()
$bad = Invoke-HttpJson 'http://127.0.0.1:1/not-listening' 700
$sw.Stop()
Assert-Eq $bad $null "Refused local port returns null"
Assert-True ($sw.ElapsedMilliseconds -lt 1200) ("Refused loopback is gated quickly, ms=" + $sw.ElapsedMilliseconds)
Assert-Eq (Invoke-HttpJson 'ftp://127.0.0.1/test' 200) $null "Unsupported scheme rejected"
Assert-Eq (Invoke-HttpJson 'not a url' 200) $null "Malformed URL rejected"
$unknown = Get-EngineSnapshot @{ Id = 'x|1'; Kind = 'mystery'; Name = 'x'; Url = 'http://127.0.0.1:1'; Port = 1; Pid = 0; EndpointDisplay = 'x' }
Assert-True (-not $unknown.Online) "Unknown adapter degrades to offline"

if ($script:Failures.Count -gt 0) {
  Write-Output ("UNIT FAIL: " + $script:Failures.Count + " of " + $script:Checks + " assertions failed.")
  exit 1
}
Write-Output ("UNIT PASS: " + $script:Checks + " assertions, 0 failed.")
exit 0
