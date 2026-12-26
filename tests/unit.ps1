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
$prom = @'
# HELP vllm:num_requests_running Number currently running.
# TYPE vllm:num_requests_running gauge
vllm:num_requests_running{engine="0",model_name="a,b"} 2.0
vllm:num_requests_running{engine="1",model_name="c"} 1.0
vllm:kv_cache_usage_perc{engine="0"} 0.42
vllm:kv_cache_usage_perc{engine="1"} 0.77
vllm:generation_tokens_total{engine="0"} 1.2e+03
vllm:time_to_first_token_seconds_sum{engine="0"} 1.5 1798231000000
vllm:time_to_first_token_seconds_count{engine="0"} 5
vllm:not_a_number{engine="0"} NaN
sglang:realtime_tokens_total{mode="decode"} 42
'@
$pm = ConvertFrom-PrometheusText $prom
Assert-Near (Get-PromSum $pm 'vllm:num_requests_running') 3.0 0.001 "Prometheus parser sums gauge labels"
Assert-Near (Get-PromMax $pm 'vllm:kv_cache_usage_perc') 0.77 0.001 "Prometheus parser keeps max gauge across labels"
Assert-Near (Get-PromSum $pm 'vllm:generation_tokens_total') 1200.0 0.001 "Prometheus parser reads scientific notation"
Assert-Near (Get-PromSum $pm 'vllm:time_to_first_token_seconds_sum') 1.5 0.001 "Prometheus parser reads histogram sum with timestamp"
Assert-Near (Get-PromSum $pm 'vllm:time_to_first_token_seconds_count') 5.0 0.001 "Prometheus parser reads histogram count"
Assert-Eq (Get-PromSum $pm 'vllm:not_a_number') $null "Prometheus parser ignores NaN"
Assert-Eq (Get-PromSum $pm 'missing:metric') $null "Prometheus missing metric is unknown, not zero"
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
$omulti = $o.Clone()
$omulti.Models = @(
  @{ Name = 'qwen3-embedding:0.6b'; Vram = 2370652077; Context = 4096; Family = 'qwen3'; Params = '595.78M'; Quant = 'Q8_0' },
  @{ Name = 'reasoncritic-7b:latest'; Vram = 6295713218; Context = 16384; Family = 'qwen3'; Params = '8.2B'; Quant = 'Q4_K_M' }
)
$vm = Format-OllamaView $omulti
Assert-True ($vm.State -eq 'generating' -and $vm.MainValue -eq '42.5' -and $vm.Aux1 -eq 'среднее 41.0' -and $vm.Aux2 -eq 'активный runner · имя модели не сопоставлено') "Ollama multi-model live rate never attributes activity to the first resident model"
Assert-Match (DetailText $vm) 'Загружено несколько моделей: tok/s считается по активным слотам; API не сообщает, какая именно модель генерирует\.' "Ollama multi-model attribution limit is explicitly disclosed"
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
$llamaSnap.PrefillLive = $true
$v = Format-LlamaView $llamaSnap @(25.0, 24.0)
Assert-Eq $v.RightValue '412 tok/s' "llama measured prefill shown like PolyStrata"
$llamaSnap.PrefillTps = $null
Assert-Eq @($v.Hist).Count 2 "llama spark gets measured history only"
$llamaSnap.PrefillTps = 412.4; $llamaSnap.PrefillLive = $false
$v = Format-LlamaView $llamaSnap @(25.0, 24.0)
Assert-Eq $v.RightValue '—' "llama frozen processed-token counter does not keep stale prefill in the live panel"
$llamaSnap.PrefillTps = $null; $llamaSnap.PrefillLive = $false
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
$vllm = @{
  Id = 'openai|http://127.0.0.1:8000'; Kind = 'openai'; Name = 'vLLM'; EngineFlavor = 'vllm'; Online = $true; Active = $true; Loaded = $true; Busy = 1102.0; SupportsTps = $true
  Models = @(@{ Id = 'Qwen/Qwen3-0.6B-Mock'; Ctx = 4096 }); Version = '0.11.0-mock'; EndpointDisplay = '127.0.0.1:8000'; Pid = 1234
  VllmRunning = 1.0; VllmWaiting = 2.0; DecodeTotal = 3560.0; PromptTokensTotal = 2048.0; PromptCachedTotal = 512.0; PromptIncludesCache = $false
  KvCachePerc = 42.0; TtftMeanSec = 0.2; MainTps = 128.0; Live = $true; MeanTps = 120.0; PrefillTps = 256.0; PrefillLive = $true
}
$v = Format-View $vllm 1 1 $false @(128.0, 120.0)
Assert-True ($v.Name -eq 'vLLM' -and $v.Kind -eq 'openai' -and $v.State -eq 'generating' -and $v.Dot -eq 'green') "vLLM runtime view identity and active state"
Assert-True ($v.MainValue -eq '128.0' -and $v.MainUnit -eq 'tok/s' -and $v.Aux1 -eq 'среднее 120.0' -and $v.RightLabel -eq 'PREFILL' -and $v.RightValue -eq '256 tok/s') "vLLM runtime hero decode/prefill"
Assert-Eq @($v.Hist).Count 2 "vLLM runtime history"
$vt = DetailText $v
Assert-Match $vt 'очередь: выполняется 1 · ожидает 2' "vLLM running and waiting requests"
Assert-Match $vt 'KV-кэш vLLM: 42\.0% занято' "vLLM KV cache occupancy, not mislabeled VRAM"
Assert-Match $vt 'счётчики: выдано 3 560 ток\. · промпт 2 048 ток\. · из кэша 512 ток\.' "vLLM cumulative counters"
Assert-Match $vt 'TTFT в среднем за всё время: 0\.200 с' "vLLM cumulative TTFT histogram mean before any fresh delta"
Assert-Match $vt 'vLLM /metrics \+ /v1/models' "vLLM telemetry source disclosed"
Assert-Match $vt 'оценки по свежему приросту aggregate-счётчиков; пауза счётчика не ноль и не старая скорость; VRAM карты API не отдаёт' "vLLM aggregate rate limits disclosed"
$vllm.Live = $false; $vllm.Active = $false; $vllm.MainTps = 128.0; $vllm.LastTps = 128.0; $vllm.MeanTps = 120.0; $vllm.PrefillTps = 256.0; $vllm.PrefillLive = $false; $vllm.VllmRunning = 0.0; $vllm.VllmWaiting = 0.0; $vllm.PromptCachedTotal = $null; $vllm.PromptIncludesCache = $true; $vllm.TtftMeanSec = $null; $vllm.KvCachePerc = $null
$v = Format-OpenAiView $vllm @(128.0, 127.0)
Assert-True ($v.State -eq 'idle' -and $v.MainValue -eq '—' -and $v.Aux1 -eq 'ожидание запроса' -and $v.Aux2 -eq '' -and $v.RightValue -eq '—' -and $null -eq $v.Hist) "vLLM idle hides retained last decode, prefill and history instead of presenting them as current"
Assert-Match (DetailText $v) 'prefill включает кэшированные токены' "vLLM missing cached counter is disclosed"
$vllm.EngineFlavor = ''; $vllm.Version = ''
$v = Format-OpenAiView $vllm $null
Assert-True ($v.MainUnit -eq 'моделей в API' -and $v.RightLabel -eq 'ПОРТ') "OpenAI-compatible inventory fallback remains when runtime flavor disappears"
$sgl = @{
  Id = 'openai|http://127.0.0.1:30000'; Kind = 'openai'; Name = 'SGLang'; EngineFlavor = 'sglang'; Online = $true; Active = $true; Loaded = $true; Busy = 1102.0; SupportsTps = $true
  Model = 'Qwen/Qwen3-0.6B-SGLang-Mock'; Version = '0.5.6-mock'; SglangAccelerator = 'NVIDIA GeForce RTX 3070'; EndpointDisplay = '127.0.0.1:30000'; Pid = 4321
  SglangRunning = 1.0; SglangWaiting = 2.0; KvCachePerc = 37.5; SglangTokensUsed = 9000.0; SglangTokensCapacity = 24000.0
  SglangMemoryWeightGB = 1.25; SglangMemoryKvGB = 2.5; SglangCacheHitPerc = 35.0; SglangReportedTps = 222.2
  DecodeTotal = 1500.0; PromptProcessed = 3700.0; MainTps = 250.0; Live = $true; MeanTps = 240.0; PrefillTps = 350.0; PrefillLive = $true
}
$v = Format-View $sgl 1 1 $false @(240.0, 250.0)
Assert-True ($v.Name -eq 'SGLang' -and $v.Kind -eq 'openai' -and $v.State -eq 'generating' -and $v.Dot -eq 'green') "SGLang runtime view identity and active state"
Assert-True ($v.MainValue -eq '250.0' -and $v.MainUnit -eq 'tok/s' -and $v.Aux1 -eq 'среднее 240.0' -and $v.RightLabel -eq 'PREFILL' -and $v.RightValue -eq '350 tok/s') "SGLang cumulative-delta hero decode/prefill"
Assert-Eq @($v.Hist).Count 2 "SGLang runtime history"
$sgt = DetailText $v
Assert-Match $sgt 'очередь: выполняется 1 · ожидает 2' "SGLang running/waiting reqs"
Assert-Match $sgt 'KV-кэш SGLang: 37\.5% · 9 000 / 24 000 ток\.' "SGLang KV token occupancy"
Assert-Match $sgt 'память модели \(по данным движка\): веса 1\.25 ГБ · KV-пул 2\.50 ГБ' "SGLang reported memory categories with engine units"
Assert-Match $sgt 'попаданий в кэш \(макс\. по DP\): 35\.0%' "SGLang max cache hit rate across DP ranks labelled honestly"
Assert-Match $sgt 'накопительно: декодировано 1 500 ток\. · prefill без кэша 3 700 ток\.' "SGLang cumulative counters"
Assert-Match $sgt 'SGLang /v1/loads\?include=all \+ /v1/models' "SGLang official endpoint disclosed"
Assert-Match $sgt 'KV-память — по данным движка' "SGLang memory semantics disclosed"
$sgl.Live = $false; $sgl.PrefillLive = $false; $sgl.PrefillTps = 350.0; $sgl.SglangReportedTps = 0.0
$v = Format-OpenAiView $sgl @(240.0, 250.0)
Assert-True ($v.State -eq 'generating' -and $v.MainValue -eq '—' -and $v.Aux1 -eq 'ожидание свежего замера' -and $v.Aux2 -eq '' -and $v.RightValue -eq '—') "SGLang active poll with flat counters hides retained decode/prefill instead of showing stale values"
$sgl.MainTps = $null; $sgl.Live = $false; $sgl.MeanTps = $null; $sgl.PrefillTps = $null; $sgl.DecodeTotal = $null; $sgl.PromptProcessed = $null; $sgl.SglangReportedTps = 222.2
$v = Format-OpenAiView $sgl $null
Assert-True ($v.MainValue -eq '222.2' -and $v.MainUnit -eq 'tok/s' -and $v.Aux1 -eq 'gen_throughput движка' -and $v.RightValue -eq '—') "SGLang official gen_throughput fallback without cumulative decode counter"
Assert-Eq $v.Aux2 'без истории до decode_moments[5]' "SGLang direct throughput does not claim history it lacks"
$sgl.Active = $false; $sgl.SglangRunning = 0.0; $sgl.SglangReportedTps = 0.0
$v = Format-OpenAiView $sgl $null
Assert-True ($v.State -eq 'idle' -and $v.MainValue -eq '—' -and $v.Aux1 -eq 'ожидание запроса' -and $v.RightValue -eq '—') "SGLang idle never fabricates rates from zero reported throughput"
$script:Histories = @{}; $script:LmHistorySeq = @{}; $script:LastActive = @{}; $script:LlamaStates = @{}; $script:ManualId = ''
function MakeVllmRaw([double]$generated) {
  return @{ Id = 'openai|http://127.0.0.1:8000'; Kind = 'openai'; Name = 'vLLM'; EngineFlavor = 'vllm'; CumulativeCounters = $true; Online = $true; Active = $true; Loaded = $true; Busy = 1100.0; SupportsTps = $true; Models = @(@{ Id = 'mock-model' }); EndpointDisplay = '127.0.0.1:8000'; VllmRunning = 1.0; VllmWaiting = 0.0; DecodeTotal = $generated; PromptTokensTotal = 64.0; PromptProcessed = 64.0; PromptIncludesCache = $false; MainTps = $null; Live = $false; LiveTps = $null; MeanTps = $null; LastTps = $null }
}
$rk = 'openai|http://127.0.0.1:8000'
$null = Resolve-MonitorState @((MakeVllmRaw 100.0)) 100.0
Assert-True (-not $script:Histories.ContainsKey($rk)) "vLLM first active poll establishes counter baseline without history"
$null = Resolve-MonitorState @((MakeVllmRaw 150.0)) 101.0
Assert-True ($script:Histories.ContainsKey($rk) -and @($script:Histories[$rk]).Count -eq 1 -and [math]::Abs([double]$script:Histories[$rk][0] - 50.0) -lt 0.001) "vLLM aggregate decode delta reaches 50 tok/s and history through UI state"
$null = Resolve-MonitorState @((MakeVllmRaw 200.0)) 102.0
Assert-True (@($script:Histories[$rk]).Count -eq 2 -and [math]::Abs([double]$script:Histories[$rk][1] - 50.0) -lt 0.001 -and [math]::Abs([double]$script:LlamaStates[$rk].LastTps - 50.0) -lt 0.001) "vLLM second delta updates mean/history once"
$tw1 = MakeVllmRaw 100.0; $tw1.TtftSum = 1.0; $tw1.TtftCount = 10.0; $twState = $null
$twState = Update-LlamaRate $tw1 $twState 1.0
Assert-Eq $tw1.TtftWindowMeanSec $null "vLLM TTFT first snapshot establishes histogram baseline"
$tw2 = MakeVllmRaw 100.0; $tw2.TtftSum = 1.3; $tw2.TtftCount = 12.0; $tw2.TtftMeanSec = (1.3 / 12.0)
$twState = Update-LlamaRate $tw2 $twState 2.0
Assert-Near $tw2.TtftWindowMeanSec 0.15 0.0001 "vLLM TTFT window mean uses sum/count deltas for new first-token observations"
$tw2v = Format-OpenAiView $tw2 $null
Assert-Match (DetailText $tw2v) 'TTFT по histogram \(первый токен в окне опроса\): 0\.150 с' "vLLM fresh TTFT window is explicitly scoped to the observation window"
Assert-True ((DetailText $tw2v) -notmatch 'TTFT в среднем за всё время') "vLLM fresh window is not mislabelled as a lifetime average"
$tw3 = MakeVllmRaw 100.0; $tw3.TtftSum = 1.3; $tw3.TtftCount = 12.0; $tw3.TtftMeanSec = (1.3 / 12.0)
$twState = Update-LlamaRate $tw3 $twState 3.0
Assert-Eq $tw3.TtftWindowMeanSec $null "vLLM flat TTFT histogram exports no stale window mean"
$tw3v = Format-OpenAiView $tw3 $null
Assert-Match (DetailText $tw3v) 'TTFT в среднем за всё время: 0\.108 с' "vLLM after a flat poll falls back to the current labelled lifetime histogram mean"
Assert-True ((DetailText $tw3v) -notmatch 'TTFT по histogram|TTFT в среднем: 0\.150') "vLLM flat poll does not present the previous window as current"
$tw4 = MakeVllmRaw 100.0; $tw4.TtftSum = 0.8; $tw4.TtftCount = 9.0; $tw4.TtftMeanSec = (0.8 / 9.0)
$twState = Update-LlamaRate $tw4 $twState 4.0
Assert-Eq $tw4.TtftWindowMeanSec $null "vLLM TTFT counter reset exports no negative or previous-window mean"
$tw4v = Format-OpenAiView $tw4 $null
Assert-Match (DetailText $tw4v) 'TTFT в среднем за всё время: 0\.089 с' "vLLM TTFT reset shows only the new current lifetime histogram mean"
Assert-True ((DetailText $tw4v) -notmatch '0\.150 с') "vLLM TTFT reset never leaks the pre-reset window mean"
$tw5 = MakeVllmRaw 100.0; $tw5.TtftSum = 1.1; $tw5.TtftCount = 12.0; $tw5.TtftMeanSec = (1.1 / 12.0)
$twState = Update-LlamaRate $tw5 $twState 5.0
Assert-Near $tw5.TtftWindowMeanSec 0.1 0.0001 "vLLM TTFT after reset measures only the fresh post-reset sum/count delta"
$ci = MakeVllmRaw 100.0; $ci.Active = $false; $ci.VllmRunning = 0.0; $ci.PromptProcessed = 50.0; $ci.PromptTokensTotal = 50.0
$ciState = $null; $ciState = Update-LlamaRate $ci $ciState 10.0
Assert-True (-not $ci.Live -and $null -eq $ci.MainTps -and $null -eq $ci.PrefillTps) "vLLM idle cumulative snapshot records baselines without showing rates"
$ci = MakeVllmRaw 120.0; $ci.PromptProcessed = 80.0; $ci.PromptTokensTotal = 80.0
$ciState = Update-LlamaRate $ci $ciState 11.0
Assert-True ($ci.Live -and [math]::Abs([double]$ci.MainTps - 20.0) -lt 0.001 -and [math]::Abs([double]$ci.PrefillTps - 30.0) -lt 0.001) "vLLM cumulative counters span idle-to-active transition to measure first decode and prefill"
$script:Histories = @{}; $script:LmHistorySeq = @{}; $script:LastActive = @{}; $script:LlamaStates = @{}; $script:ManualId = ''
$cadence = @(0.0, 0.0, 0.0, 15.0, 15.0, 15.0, 30.0); $cViews = @()
for ($i = 0; $i -lt $cadence.Count; $i++) {
  $crow = MakeVllmRaw ([double]$cadence[$i]); $crow.PromptProcessed = 0.0
  $crow.EngineFlavor = 'sglang'; $crow.Name = 'SGLang'; $crow.CumulativePeriodicCounters = $true
  $cstate = Resolve-MonitorState @($crow) ([double](10 + $i))
  $cViews += $cstate.View
}
Assert-True ($cViews[0].MainValue -eq '—' -and $cViews[1].MainValue -eq '—' -and $cViews[2].MainValue -eq '—') "SGLang-style repeated cumulative decode snapshots are not shown as zero or live before change"
Assert-True ($cViews[3].MainValue -eq '5.0' -and $cViews[3].Aux1 -eq 'среднее 5.0') "periodic cumulative counter jump 0-to-15 over three seconds displays 5.0 tok/s, not 15.0"
Assert-True ($cViews[4].MainValue -eq '—' -and $cViews[5].MainValue -eq '—' -and $cViews[4].Aux1 -eq 'ожидание свежего замера') "flat polls between periodic SGLang snapshots show no stale live rate"
Assert-True ($cViews[6].MainValue -eq '5.0' -and $cViews[6].Aux1 -eq 'среднее 5.0' -and [math]::Abs([double]$script:LlamaStates[$rk].LastTps - 5.0) -lt 0.001) "second periodic jump keeps mean at 5.0 rather than biased 15.0"
Assert-True (@($script:Histories[$rk]).Count -eq 2 -and [math]::Abs([double]$script:Histories[$rk][0] - 5.0) -lt 0.001 -and [math]::Abs([double]$script:Histories[$rk][1] - 5.0) -lt 0.001 -and @($cViews[6].Hist).Count -eq 2) "periodic SGLang publication history records 5.0 tok/s samples only on real positive deltas"
$script:Histories = @{}; $script:LmHistorySeq = @{}; $script:LastActive = @{}; $script:LlamaStates = @{}; $script:ManualId = ''
$firstJump = @(@{ At = 9.0; Total = 0.0; Active = $false }, @{ At = 10.0; Total = 15.0; Active = $true }, @{ At = 11.0; Total = 15.0; Active = $true }, @{ At = 12.0; Total = 15.0; Active = $true }, @{ At = 13.0; Total = 30.0; Active = $true })
$jViews = @(); $jEarlyOk = $true
foreach ($pt in $firstJump) {
  $jraw = MakeVllmRaw ([double]$pt.Total); $jraw.PromptProcessed = 0.0
  $jraw.EngineFlavor = 'sglang'; $jraw.Name = 'SGLang'; $jraw.CumulativePeriodicCounters = $true; $jraw.Active = [bool]$pt.Active
  if (-not $pt.Active) { $jraw.VllmRunning = 0.0 }
  $jViews += (Resolve-MonitorState @($jraw) ([double]$pt.At)).View
  if ([double]$pt.At -lt 13.0 -and $script:Histories.ContainsKey($rk)) { $jEarlyOk = $false }
}
Assert-True ($jViews[0].MainValue -eq '—' -and $jViews[1].MainValue -eq '—' -and $jViews[2].MainValue -eq '—' -and $jViews[3].MainValue -eq '—' -and $jEarlyOk) "SGLang first changed snapshot after idle is baseline only, never a biased first speed or history sample"
Assert-True ($jViews[4].MainValue -eq '5.0' -and $jViews[4].Aux1 -eq 'среднее 5.0' -and @($script:Histories[$rk]).Count -eq 1) "SGLang rate after idle is measured only between subsequent published change and stays unbiased 5.0 tok/s"
$pcadence = @(0.0, 0.0, 0.0, 30.0, 30.0, 30.0, 60.0); $pviews = @()
for ($i = 0; $i -lt $pcadence.Count; $i++) {
  $prow = MakeVllmRaw 0.0; $prow.PromptProcessed = [double]$pcadence[$i]
  $pstate = Resolve-MonitorState @($prow) ([double](20 + $i))
  $pviews += $pstate.View
}
Assert-True ($pviews[0].RightValue -eq '—' -and $pviews[2].RightValue -eq '—') "periodic cumulative prompt counter without change shows no fabricated prefill"
Assert-True ($pviews[3].RightValue -eq '30.0 tok/s' -and $pviews[4].RightValue -eq '—' -and $pviews[5].RightValue -eq '—') "prefill delta is live only on the poll where cumulative prompt tokens advance (official prefill snapshots are immediate, not decode-batched)"
Assert-True ($pviews[6].RightValue -eq '30.0 tok/s' -and [math]::Abs([double]$script:LlamaStates[$rk].LastPrefill - 30.0) -lt 0.001) "next prefill advance is measured against the adjacent poll, not charged the frozen decode wait"
$np = MakeVllmRaw 100.0; $np.PromptProcessed = 100.0; $npState = $null
$npState = Update-LlamaRate $np $npState 30.0
$np = MakeVllmRaw 100.0; $np.PromptProcessed = 100.0
$npState = Update-LlamaRate $np $npState 31.0
Assert-True (-not $np.PrefillLive -and $null -eq $np.PrefillTps) "vLLM flat prompt counter during decode exports no stale prefill"
$np = MakeVllmRaw 101.0; $np.PromptProcessed = 110.0
$npState = Update-LlamaRate $np $npState 32.0
Assert-True ($np.PrefillLive -and [math]::Abs([double]$np.PrefillTps - 10.0) -lt 0.001) "vLLM next request prefill 10 tokens in the fresh one-second poll is 10 tok/s, not diluted by prior decode wait"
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

# --- explicit stop: only verified local adapters are planned/terminated --------
function MakeStopProc([int]$id, [int]$parent, [string]$name, [string]$cmd, [string]$created = "2026-12-26T01:00:00") {
  return [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; Name = $name; CommandLine = $cmd; CreationDate = $created }
}
$sp = @(
  (MakeStopProc 100 1 'llama-server.exe' 'C:\Ollama\lib\ollama\llama-server.exe --port 51370' 't100'),
  (MakeStopProc 101 100 'worker.exe' 'child of llama' 't101'),
  (MakeStopProc 102 101 'grandchild.exe' 'grandchild' 't102'),
  (MakeStopProc 200 1 'python.exe' 'python -m http.server 8000' 't200'),
  (MakeStopProc 300 1 'LM Studio.exe' 'C:\LM Studio\LM Studio.exe' 't300'),
  (MakeStopProc 301 300 'llmster.exe' 'C:\LM Studio\llmster.exe daemon' 't301'),
  (MakeStopProc 302 301 'llama-server.exe' 'C:\LM Studio\resources\llama-server.exe --port 1234' 't302'),
  (MakeStopProc 500 499 'ollama.exe' 'C:\Ollama\ollama.exe serve' 't500'),
  (MakeStopProc 499 1 'ollama app.exe' 'C:\Ollama\ollama app.exe' 't499'),
  (MakeStopProc 501 500 'llama-server.exe' 'runner child' 't501'),
  (MakeStopProc 600 1 'python.exe' 'python C:\ComfyUI\main.py --listen' 't600'),
  (MakeStopProc 700 1 'python.exe' 'python D:\PolyStrata\server.py' 't700'),
  (MakeStopProc 800 1 'python.exe' 'python -m vllm.entrypoints.openai.api_server --port 8000' 't800'),
  (MakeStopProc 900 1 'com.docker.backend.exe' 'docker backend' 't900')
)
$treeNodes = @(Get-ProcessTreeNodes 100 $sp)
Assert-True ($treeNodes.Count -eq 3 -and $treeNodes[0].Proc.Name -eq 'grandchild.exe' -and [int]$treeNodes[0].Depth -eq 2) "stop process tree discovers descendants deepest-first"
$stopSnaps = @(
  @{ Id = 'llama|100'; Kind = 'llamacpp'; Name = 'llama.cpp'; Online = $true; Pid = 100; Port = 51370; Url = 'http://127.0.0.1:51370'; EngineFlavor = '' },
  @{ Id = 'generic|200'; Kind = 'openai'; Name = 'OpenAI API'; Online = $true; Pid = 200; Port = 8000; Url = 'http://127.0.0.1:8000'; EngineFlavor = '' },
  @{ Id = 'lm|302'; Kind = 'lmstudio'; Name = 'LM Studio'; Online = $true; Pid = 302; Port = 1234; Url = 'http://127.0.0.1:1234'; EngineFlavor = '' },
  @{ Id = 'ollama|500'; Kind = 'ollama'; Name = 'Ollama'; Online = $true; Pid = 500; Port = 11434; Url = 'http://127.0.0.1:11434'; EngineFlavor = '' },
  @{ Id = 'comfy|600'; Kind = 'comfyui'; Name = 'ComfyUI'; Online = $true; Pid = 600; Port = 8188; Url = 'http://127.0.0.1:8188'; EngineFlavor = '' },
  @{ Id = 'poly|700'; Kind = 'polystrata'; Name = 'PolyStrata'; Online = $true; Pid = 700; Port = 8080; Url = 'http://127.0.0.1:8080'; EngineFlavor = '' },
  @{ Id = 'vllm|800'; Kind = 'openai'; Name = 'vLLM'; Online = $true; Pid = 800; Port = 8000; Url = 'http://127.0.0.1:8000'; EngineFlavor = 'vllm' },
  @{ Id = 'sgl-docker|900'; Kind = 'openai'; Name = 'SGLang'; Online = $true; Pid = 900; Port = 30000; Url = 'http://127.0.0.1:30000'; EngineFlavor = 'sglang' },
  @{ Id = 'proc|101'; Kind = 'process'; Name = 'worker'; Online = $true; Pid = 101; Port = 0; Url = ''; EngineFlavor = '' },
  @{ Id = 'offline'; Kind = 'polystrata'; Name = 'PolyStrata'; Online = $false; Pid = 700; Port = 8080; Url = 'http://127.0.0.1:8080'; EngineFlavor = '' },
  @{ Id = 'ghost'; Kind = 'llamacpp'; Name = 'llama.cpp'; Online = $true; Pid = 999; Port = 9999; Url = 'http://127.0.0.1:9999'; EngineFlavor = '' }
)
$stopPlan = Get-EngineStopPlan $stopSnaps $sp
$byKey = @{}; foreach ($e in $stopPlan.Entries) { $byKey[$e.Kind + '|' + $e.Pid] = $e }
Assert-True ($stopPlan.Entries.Count -eq 7) "stop plan includes only seven verified controllable online engines"
Assert-True ($byKey['llamacpp|100'].Method -eq 'stop-tree' -and $byKey['llamacpp|100'].RootName -eq 'llama-server.exe') "stop plan accepts API-verified llama-server"
Assert-True ($byKey['lmstudio|300'].Method -eq 'lmstudio-cli-tree' -and $byKey['lmstudio|300'].Port -eq 1234) "stop plan prefers graceful LM Studio CLI plus process-tree fallback"
Assert-True ($byKey.ContainsKey('ollama|499') -and $byKey['ollama|499'].Method -eq 'ollama-unload-tree' -and $byKey['ollama|499'].Pid -eq 499) "stop plan includes Ollama app+serve+runner tree for unload then stop"
Assert-True ($byKey['comfyui|600'].Method -eq 'stop-tree' -and $byKey['polystrata|700'].Method -eq 'stop-tree' -and $byKey['openai|800'].Method -eq 'stop-tree') "stop plan covers verified ComfyUI, PolyStrata and native vLLM"
Assert-True ($byKey['openai|900'].Method -eq 'docker-stop' -and $byKey['openai|900'].Port -eq 30000) "Docker-published SGLang is stopped by container, never by killing shared Docker backend"
$skipGeneric = @($stopPlan.Skipped | Where-Object { $_.Port -eq 8000 -and $_.Reason -eq 'not-stoppable' })
$skipGhost = @($stopPlan.Skipped | Where-Object { $_.Port -eq 9999 -and $_.Reason -eq 'process-not-found' })
Assert-True ($skipGeneric.Count -ge 1 -and $skipGhost.Count -eq 1) "generic OpenAI inventory and vanished PIDs are skipped with reasons"
Assert-True (-not $stopPlan.Skipped.Reason.Contains('pid-unavailable') -and -not $byKey.ContainsKey('')) "offline and process-only fallbacks never enter kill list"
$fakeResult = @{ Stopped = @('Ollama :11434 :PID 499'); Unloaded = @('reasoncritic-7b:latest'); AlreadyStopped = @(); Skipped = @($stopPlan.Skipped); Errors = @(); Notes = @() }
$stopText = Format-StopResultText $fakeResult
Assert-Match $stopText 'Stopped = 1' "stop report counts stopped engines"; Assert-Match $stopText 'UnloadedModel = reasoncritic-7b:latest' "stop report lists unloaded model"
Assert-Match $stopText 'SkippedItem = OpenAI API:8000 \(not-stoppable\)' "stop report explains skipped unknown engine"
$sleeper = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList @('-NoProfile','-Command','Start-Sleep -Seconds 45') -PassThru -WindowStyle Hidden
try {
  $realProcs = @(Get-CimInstance Win32_Process)
  $sleeperCim = @($realProcs | Where-Object { [int]$_.ProcessId -eq $sleeper.Id })[0]
  $realCreated = [string]$sleeperCim.CreationDate
  $wrongName = Stop-VerifiedProcessTree $sleeper.Id @('definitely-not-powershell') $realCreated $realProcs
  Assert-True (-not $wrongName.Success -and $wrongName.Reason -eq 'identity-mismatch' -and $null -ne (Get-Process -Id $sleeper.Id -ErrorAction SilentlyContinue)) "stop guard refuses wrong executable identity without terminating it"
  $wrongCreation = Stop-VerifiedProcessTree $sleeper.Id @('powershell') '1999-01-01T00:00:00' $realProcs
  Assert-True (-not $wrongCreation.Success -and $wrongCreation.Reason -eq 'creation-mismatch' -and $null -ne (Get-Process -Id $sleeper.Id -ErrorAction SilentlyContinue)) "stop guard refuses recycled/stale PID creation time"
  $protectedStop = Stop-VerifiedProcessTree $sleeper.Id @('powershell') $realCreated $realProcs -ProtectedPids @($sleeper.Id)
  Assert-True (-not $protectedStop.Success -and $protectedStop.Reason -eq 'protected-pid' -and $null -ne (Get-Process -Id $sleeper.Id -ErrorAction SilentlyContinue)) "stop guard never terminates explicitly protected PID"
  $goodStop = Stop-VerifiedProcessTree $sleeper.Id @('powershell') $realCreated $realProcs
  Assert-True ($goodStop.Success -and -not $goodStop.AlreadyStopped -and $goodStop.StoppedPids -contains $sleeper.Id -and $null -eq (Get-Process -Id $sleeper.Id -ErrorAction SilentlyContinue)) "verified owned test process is terminated and observed gone"
} finally { if (Get-Process -Id $sleeper.Id -ErrorAction SilentlyContinue) { Stop-Process -Id $sleeper.Id -Force -ErrorAction SilentlyContinue } }

if ($script:Failures.Count -gt 0) {
  Write-Output ("UNIT FAIL: " + $script:Failures.Count + " of " + $script:Checks + " assertions failed.")
  exit 1
}
Write-Output ("UNIT PASS: " + $script:Checks + " assertions, 0 failed.")
exit 0
