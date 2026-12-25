# strata-overlay.ps1 — compact always-on-top translucent PolyStrata live monitor.
# Version-independent: reads the public HTTP API (/metrics primary, /v1/status fallback),
# every field is optional (missing -> "—").  No engine internals, no direct process access.
# Control: drag by header, wheel = window opacity, X button / Esc = close.
#
# Settings resolve in this order (later wins):
#   built-in defaults < overlay.config.json beside this script < environment < CLI parameters
# CLI parameters override overlay.config.json.  The API key is never stored in the repo:
# it is read from the apiKeyEnv environment variable, or from the PolyStrata server JSON
# at configPath as a last resort.
param(
  [string]$BaseUrl = "",
  [string]$ConfigPath = "",
  [int]$IntervalMs = 0,
  [switch]$Snapshot
)
$ErrorActionPreference = "Stop"
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
$script:GB = 1GB

# ---- portable settings -------------------------------------------------------
$script:Settings = @{
  baseUrl    = "http://127.0.0.1:8080"
  configPath = ""
  intervalMs = 1000
  apiKeyEnv  = "POLYSTRATA_API_KEY"
}
$script:SettingsFile = Join-Path $PSScriptRoot "overlay.config.json"
if (Test-Path -LiteralPath $script:SettingsFile) {
  try {
    $userCfg = Get-Content -LiteralPath $script:SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($key in @("baseUrl", "configPath", "intervalMs", "apiKeyEnv")) {
      $prop = $userCfg.PSObject.Properties[$key]
      if ($null -ne $prop -and $null -ne $prop.Value -and [string]$prop.Value -ne "") { $script:Settings[$key] = $prop.Value }
    }
  } catch {
    Write-Warning ("overlay.config.json ignored: " + $_.Exception.Message)
  }
}
if ($env:POLYSTRATA_CONFIG) { $script:Settings.configPath = $env:POLYSTRATA_CONFIG }
if ($BaseUrl) { $script:Settings.baseUrl = $BaseUrl }
if ($ConfigPath) { $script:Settings.configPath = $ConfigPath }
if ($IntervalMs -gt 0) { $script:Settings.intervalMs = $IntervalMs }
$script:BaseUrl = ([string]$script:Settings.baseUrl).Trim().TrimEnd("/")
$script:IntervalMs = [Math]::Max(250, [int]$script:Settings.intervalMs)
$script:ApiKeyEnv = [string]$script:Settings.apiKeyEnv
$script:ConfigPath = ""
if ($script:Settings.configPath) {
  $cp = [Environment]::ExpandEnvironmentVariables([string]$script:Settings.configPath)
  if (-not [System.IO.Path]::IsPathRooted($cp)) { $cp = Join-Path $PSScriptRoot $cp }
  $script:ConfigPath = $cp
}
$script:ApiKey = ""
$script:LogPath = Join-Path $PSScriptRoot "overlay.log"

function Get-Field($obj, [string]$name) {
  if ($null -eq $obj) { return $null }
  try {
    $p = $obj.PSObject.Properties[$name]
    if ($null -ne $p) { return $p.Value }
  } catch { }
  return $null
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
function Invoke-Api([string]$path, [int]$timeoutMs = 1800) {
  $req = [System.Net.HttpWebRequest]::Create($script:BaseUrl + $path)
  $req.Method = "GET"
  $req.Timeout = $timeoutMs
  $req.ReadWriteTimeout = $timeoutMs
  $req.Accept = "application/json"
  $req.Proxy = $null
  $req.KeepAlive = $false
  if ($script:ApiKey) { $req.Headers.Add("Authorization", "Bearer " + $script:ApiKey) }
  $resp = $null
  try {
    $resp = $req.GetResponse()
    $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    $txt = $reader.ReadToEnd()
    $reader.Close()
    return ($txt | ConvertFrom-Json)
  } catch {
    return $null
  } finally {
    if ($resp) { $resp.Close() }
  }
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

# Collect everything the overlay shows into a flat hashtable. Tolerant to missing fields/endpoints.
function Get-Snap {
  $s = @{ Online = $false; MetricsOk = $false }
  $metrics = Invoke-Api "/metrics"
  $status = Invoke-Api "/v1/status"
  if ($null -eq $metrics -and $null -eq $status) {
    $k = Get-ApiKey
    if ($k -and $k -ne $script:ApiKey) { $script:ApiKey = $k; $metrics = Invoke-Api "/metrics"; $status = Invoke-Api "/v1/status" }
  }
  if ($null -eq $metrics -and $null -eq $status) { return $s }
  $s.Online = $true
  $s.MetricsOk = ($null -ne $metrics)

  $eng = Get-Field $metrics "engine"; $live = Get-Field $metrics "live"; $hw = Get-Field $metrics "hardware"
  $tot = Get-Field $metrics "totals"; $hist = Get-Field $metrics "history"; $reqs = @(Get-Field $metrics "requests")
  $stLast = Get-Field $status "last_timings"; $stAct = Get-Field $status "activity"
  $stMach = Get-Field $status "machine"; $stGpu = Get-Field $stMach "gpu"; $stRam = Get-Field $stMach "ram"
  $last = $null
  if ($reqs.Count -gt 0 -and $null -ne $reqs[0]) { $last = $reqs[0] }

  $s.Model = [string](Pick (Get-Field $eng "model") (Get-Field $status "model"))
  $s.Ver = [string](Pick (Pick (Get-Field $eng "version") (Get-Field $eng "engine")) (Get-Field $status "engine"))
  $s.Ctx = Pick (Get-Field $eng "context") (Get-Field $eng "max_context")
  if ($null -eq $s.Ctx) { $s.Ctx = Get-Field $status "cache_max_tokens" }
  $s.Loaded = Get-Field $status "loaded"
  $s.Uptime = Get-Field $status "uptime_s"

  $state = [string](Get-Field $live "state")
  if (-not $state) {
    if ($s.Loaded -eq $false) { $state = "выгружена" } elseif ($s.Loaded -eq $true) { $state = "idle" } else { $state = "—" }
  }
  $s.State = $state
  $s.Phase = [string](Get-Field $live "phase")
  $s.Queued = Get-Field $live "queued"
  $s.IsGen = ($state -eq "generating")

  $tps = Get-Field $live "tok_s"; $tpsMean = Get-Field $live "tok_s_mean"; $pre = Get-Field $live "prefill_tok_s_mean"
  $s.LastTps = Pick (Get-Field $last "decode_tok_s") (Get-Field $stLast "predicted_per_second")
  if ($s.IsGen -and $null -ne $tps) {
    $s.MainTps = $tps; $s.MainMode = "live"; $s.MeanTps = Pick $tpsMean (Get-Field $hw "tok_s_mean")
  } else {
    $s.MainTps = $s.LastTps; $s.MainMode = "last"; $s.MeanTps = $tpsMean
  }
  $s.WindowS = Get-Field $live "tok_s_window_s"
  if ($null -ne $pre -and [double]$pre -gt 0) { $s.Prefill = $pre } else { $s.Prefill = Pick (Get-Field $stLast "prompt_per_second") $null }

  # live request numbers (only while generating); idle -> from newest finished request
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

# Text rendering (pure: snap -> hashtable of strings) — also used by -Snapshot for headless tests.
function Format-Snap($s) {
  $o = @{}
  if (-not $s.Online) {
    $o.Online = $false; $o.State = "нет связи"; $o.Dot = "red"; $o.Sub = "PolyStrata · сервер не отвечает"
    $o.Speed = "—"; $o.SpeedSub = ""; $o.SpeedSub2 = ""; $o.Pre = "—"
    $o.LinePrompt = "промпт —"; $o.LineGen = "генерация —"; $o.LineExperts = "эксперты —"; $o.LineDrafts = "драфты —"
    $o.LineGpu = "GPU —"; $o.LineSys = "CPU/RAM —"; $o.LineTotals = "итого —"
    return $o
  }
  $o.Online = $true
  $sub = $s.Model
  if (-not $sub) { $sub = "PolyStrata" }
  if ($s.Ver) { $sub += " · v" + $s.Ver }
  if ($null -ne $s.Ctx) { $sub += " · ctx " + (FmtCtx $s.Ctx) }
  $o.Sub = $sub
  if ($s.State -eq "generating") { $o.Dot = "green" } elseif ($s.State -eq "idle") { $o.Dot = "slate" } elseif ($s.State -eq "выгружена") { $o.Dot = "dim" } else { $o.Dot = "amber" }
  $o.State = $s.State
  if ($s.Phase) { $o.State += " · " + $s.Phase }
  $o.Speed = FmtN $s.MainTps "0.0"
  if ($s.MainMode -eq "live") {
    $o.SpeedSub = "среднее " + (FmtN $s.MeanTps "0.0")
    if ($null -ne $s.LastTps) { $o.SpeedSub2 = "прошлый ответ " + (FmtN $s.LastTps "0.0") } else { $o.SpeedSub2 = "" }
  } else {
    if ($null -ne $s.MainTps) { $o.SpeedSub = "последний ответ" } else { $o.SpeedSub = "" }
    if ($null -ne $s.MeanTps -and [double]$s.MeanTps -gt 0) { $o.SpeedSub2 = "среднее " + (FmtN $s.MeanTps "0.0") } else { $o.SpeedSub2 = "" }
  }
  if ($null -ne $s.Prefill -and [double]$s.Prefill -gt 0) { $o.Pre = (FmtRate $s.Prefill) + " tok/s" } else { $o.Pre = "—" }

  $a = "промпт —"
  if ($null -ne $s.Prompt) {
    $a = "промпт " + (FmtI $s.Prompt)
    if ($null -ne $s.Reused -and [double]$s.Prompt -gt 0) {
      $pct = [int][math]::Round(100.0 * [double]$s.Reused / [double]$s.Prompt)
      $a += " · кэш " + (FmtI $s.Reused) + " (" + $pct + "%)"
    }
    if ($null -ne $s.Elapsed -and $s.IsGen) { $a += " · " + (FmtN $s.Elapsed "0.0") + " с" }
  }
  $o.LinePrompt = $a

  $b = "генерация —"
  if ($null -ne $s.Gen) {
    if ($s.IsGen) {
      $b = "генерация " + (FmtI $s.Gen)
      if ($null -ne $s.MaxTok -and [double]$s.MaxTok -gt 0) { $b += " / " + (FmtI $s.MaxTok) }
      if ($null -ne $s.Elapsed) { $b += " · " + (FmtN $s.Elapsed "0.0") + " с" }
    } else {
      $b = "ответ " + (FmtI $s.Gen) + " ток."
      if ($null -ne $s.Elapsed) { $b += " · " + (FmtN $s.Elapsed "0.0") + " с" }
    }
  }
  $o.LineGen = $b

  $o.LineExperts = "эксперты " + (FmtI $s.ExpertSlots) + " в VRAM · кэш " + (FmtI $s.CacheMib) + " МиБ · своб. " + (FmtI $s.VramFree) + " МиБ · рез. " + (FmtI $s.Reserve)

  $d = "драфты —"
  if ($null -ne $s.DraftOff -and [double]$s.DraftOff -gt 0 -and $null -ne $s.DraftAcc) {
    $pct = [int][math]::Round(100.0 * [double]$s.DraftAcc / [double]$s.DraftOff)
    $d = "драфты " + (FmtI $s.DraftAcc) + "/" + (FmtI $s.DraftOff) + " (" + $pct + "%)"
  }
  if ($null -ne $s.LastDraftOff -and [double]$s.LastDraftOff -gt 0 -and $null -ne $s.LastDraftAcc) {
    $pct2 = [int][math]::Round(100.0 * [double]$s.LastDraftAcc / [double]$s.LastDraftOff)
    $d += " · посл. " + $pct2 + "%"
  }
  if ($null -ne $s.Queued) { $d += " · очередь " + (FmtI $s.Queued) }
  $o.LineDrafts = $d

  $g = @()
  if ($null -ne $s.GpuUtil) { $g += "GPU " + (FmtN $s.GpuUtil "0") + "%" } else { $g += "GPU —" }
  if ($null -ne $s.GpuTemp) { $g += (FmtN $s.GpuTemp "0") + "°C" }
  if ($null -ne $s.GpuPower) { $g += (FmtN $s.GpuPower "0") + " Вт" }
  if ($null -ne $s.MemUsed -and $null -ne $s.MemTotal -and [double]$s.MemTotal -gt 0) {
    $g += "VRAM " + (FmtN ([double]$s.MemUsed / $script:GB) "0.0") + "/" + (FmtN ([double]$s.MemTotal / $script:GB) "0.0") + " ГиБ"
  } elseif ($null -ne $s.MemUsedMib -and $null -ne $s.MemTotalMib -and [double]$s.MemTotalMib -gt 0) {
    $g += "VRAM " + (FmtN ([double]$s.MemUsedMib / 1024.0) "0.0") + "/" + (FmtN ([double]$s.MemTotalMib / 1024.0) "0.0") + " ГиБ"
  }
  $o.LineGpu = ($g -join " · ")

  $y = @()
  if ($null -ne $s.Cpu) { $y += "CPU " + (FmtN $s.Cpu "0") + "%" }
  if ($null -ne $s.RamUsed -and $null -ne $s.RamTotal -and [double]$s.RamTotal -gt 0) {
    $y += "RAM " + (FmtN ([double]$s.RamUsed / $script:GB) "0.0") + "/" + (FmtN ([double]$s.RamTotal / $script:GB) "0.0") + " ГиБ"
  } elseif ($null -ne $s.RamUsedGib -and $null -ne $s.RamTotalGib) {
    $y += "RAM " + (FmtN $s.RamUsedGib "0.0") + "/" + (FmtN $s.RamTotalGib "0.0") + " ГиБ"
  }
  if ($null -ne $s.Uptime) { $y += "аптайм " + (FmtUptime $s.Uptime) }
  if ($y.Count -eq 0) { $y = @("CPU/RAM —") }
  $o.LineSys = ($y -join " · ")

  $t = @()
  if ($null -ne $s.TotReq) { $t += "итого " + (FmtI $s.TotReq) + " запр." }
  if ($null -ne $s.TotOut) { $t += "выдано " + (FmtI $s.TotOut) + " ток." }
  if ($null -ne $s.TotIn) { $t += "вход " + (FmtI $s.TotIn) + " ток." }
  if ($t.Count -eq 0) { $t = @("итого —") }
  $o.LineTotals = ($t -join " · ")
  return $o
}

if ($Snapshot) {
  $script:ApiKey = Get-ApiKey
  $snap = Get-Snap
  $txt = Format-Snap $snap
  $txt.GetEnumerator() | Sort-Object Key | ForEach-Object { "{0} = {1}" -f $_.Key, $_.Value }
  if ($snap.Online -and $null -ne $snap.Hist) { "HistCount = " + $snap.Hist.Count + " max=" + (($snap.Hist | Measure-Object -Maximum).Maximum) }
  exit 0
}

# ---- GUI ----
# single instance: named mutex (auto-released by OS when the process exits/crashes)
$mutexName = "Local\PolyStrataOverlayWidget"
$script:Mutex = $null
try {
  $script:Mutex = [System.Threading.Mutex]::OpenExisting($mutexName)
  exit 0
} catch { }
try { $script:Mutex = New-Object System.Threading.Mutex($false, $mutexName) } catch { $script:Mutex = $null }

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="PolyStrata Monitor" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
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
          <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Ellipse x:Name="Dot" Width="8" Height="8" Fill="#64748B" VerticalAlignment="Center" Margin="0,0,8,0"/>
        <TextBlock Grid.Column="1" Text="PolyStrata" FontSize="13" FontWeight="SemiBold" Foreground="#F1F5F9" VerticalAlignment="Center"/>
        <TextBlock x:Name="StateText" Grid.Column="2" Text="…" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,8,0"/>
        <Button x:Name="CloseBtn" Grid.Column="3" Content="✕" Width="22" Height="22" FontSize="11" Foreground="#94A3B8" Background="Transparent" BorderThickness="0" Padding="0" Cursor="Hand" ToolTip="Закрыть" Focusable="False"/>
      </Grid>
      <TextBlock x:Name="SubText" Text="подключение…" FontSize="10.5" Foreground="#7C8BA1" Margin="16,1,0,0" TextTrimming="CharacterEllipsis"/>
      <Grid Margin="0,6,0,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom">
          <TextBlock x:Name="MainSpeed" Text="—" FontFamily="Consolas" FontSize="30" FontWeight="Bold" Foreground="#6EE7A7" VerticalAlignment="Bottom"/>
          <TextBlock x:Name="MainUnit" Text="tok/s" FontFamily="Consolas" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Bottom" Margin="5,0,0,5"/>
        </StackPanel>
        <StackPanel Grid.Column="1" VerticalAlignment="Bottom" Margin="12,0,0,4">
          <TextBlock x:Name="SpeedSub" Text=" " FontSize="10.5" Foreground="#94A3B8"/>
          <TextBlock x:Name="SpeedSub2" Text=" " FontSize="10.5" Foreground="#64748B"/>
        </StackPanel>
        <StackPanel Grid.Column="2" VerticalAlignment="Bottom">
          <TextBlock Text="PREFILL" FontSize="8.5" FontWeight="SemiBold" Foreground="#64748B" HorizontalAlignment="Right" Margin="0,0,1,0"/>
          <TextBlock x:Name="PrefillVal" Text="—" FontFamily="Consolas" FontSize="15" FontWeight="Bold" Foreground="#7DD3FC" HorizontalAlignment="Right"/>
        </StackPanel>
      </Grid>
      <Canvas x:Name="SparkCanvas" Height="24" Width="354" Margin="0,5,0,3" ClipToBounds="True" HorizontalAlignment="Left">
        <Line X1="0" Y1="12" X2="354" Y2="12" Stroke="#14FFFFFF" StrokeThickness="1"/>
        <Polyline x:Name="SparkLine" Stroke="#6EE7A7" StrokeThickness="1.5" StrokeLineJoin="Round"/>
      </Canvas>
      <TextBlock x:Name="LinePrompt" FontSize="11" Foreground="#CBD5E1" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="LineGen" FontSize="11" Foreground="#CBD5E1" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="LineExperts" FontSize="11" Foreground="#CBD5E1" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="LineDrafts" FontSize="11" Foreground="#CBD5E1" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
      <Border Height="1" Background="#1AFFFFFF" Margin="0,7,0,5"/>
      <TextBlock x:Name="LineGpu" FontSize="11" Foreground="#93C5FD" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="LineSys" FontSize="11" Foreground="#94A3B8" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="LineTotals" FontSize="10.5" Foreground="#7C8BA1" Margin="0,4,0,0" TextTrimming="CharacterEllipsis"/>
    </StackPanel>
  </Border>
</Window>
'@

try {
  $xmlReader = New-Object System.Xml.XmlNodeReader ([xml]$script:Xaml)
  $script:Win = [Windows.Markup.XamlReader]::Load($xmlReader)
} catch {
  Add-Content -LiteralPath $script:LogPath -Value ("{0} XAML load error: {1}" -f (Get-Date -Format "o"), $_.Exception.Message) -Encoding UTF8
  throw
}
$nb = { param($n) $script:Win.FindName($n) }
$script:Ui = @{
  Dot = & $nb "Dot"; StateText = & $nb "StateText"; CloseBtn = & $nb "CloseBtn"; DragBar = & $nb "DragBar"
  SubText = & $nb "SubText"; MainSpeed = & $nb "MainSpeed"; SpeedSub = & $nb "SpeedSub"; SpeedSub2 = & $nb "SpeedSub2"
  PrefillVal = & $nb "PrefillVal"; SparkLine = & $nb "SparkLine"; LinePrompt = & $nb "LinePrompt"; LineGen = & $nb "LineGen"
  LineExperts = & $nb "LineExperts"; LineDrafts = & $nb "LineDrafts"; LineGpu = & $nb "LineGpu"; LineSys = & $nb "LineSys"; LineTotals = & $nb "LineTotals"
}
$bc = New-Object System.Windows.Media.BrushConverter
$script:C = @{
  Green = $bc.ConvertFromString("#6EE7A7"); Blue = $bc.ConvertFromString("#7DD3FC"); Amber = $bc.ConvertFromString("#FBBF24")
  Red = $bc.ConvertFromString("#F87171"); Slate = $bc.ConvertFromString("#94A3B8"); Dim = $bc.ConvertFromString("#64748B")
}
$script:Hist = New-Object System.Collections.Generic.List[double]
$script:Ui.SparkLine.Stroke = $script:C.Green
$script:Ui.MainSpeed.Foreground = $script:C.Green
$script:Ui.DragBar.Add_MouseLeftButtonDown({ try { $script:Win.DragMove() } catch { } })
$script:Ui.CloseBtn.Add_Click({ try { $script:Win.Close() } catch { } })
$script:Win.Add_MouseWheel({
  param($s, $e)
  $d = if ($e.Delta -gt 0) { 0.07 } else { -0.07 }
  $op = $script:Win.Opacity + $d
  if ($op -lt 0.35) { $op = 0.35 }
  if ($op -gt 1.0) { $op = 1.0 }
  $script:Win.Opacity = $op
})
$script:Win.Add_KeyDown({ param($s, $e) if ($e.Key -eq [System.Windows.Input.Key]::Escape) { try { $script:Win.Close() } catch { } } })

$script:Update = {
  try {
    if (-not $script:ApiKey) { $script:ApiKey = Get-ApiKey }
    $snap = Get-Snap
    $t = Format-Snap $snap
    $ui = $script:Ui
    if (-not $snap.Online) {
      $ui.Dot.Fill = $script:C.Red; $ui.StateText.Text = $t.State; $ui.StateText.Foreground = $script:C.Red
      $ui.SubText.Text = $t.Sub
      return
    }
    if ($t.Dot -eq "green") { $ui.Dot.Fill = $script:C.Green; $ui.StateText.Foreground = $script:C.Green }
    elseif ($t.Dot -eq "slate") { $ui.Dot.Fill = $script:C.Slate; $ui.StateText.Foreground = $script:C.Slate }
    elseif ($t.Dot -eq "amber") { $ui.Dot.Fill = $script:C.Amber; $ui.StateText.Foreground = $script:C.Amber }
    else { $ui.Dot.Fill = $script:C.Dim; $ui.StateText.Foreground = $script:C.Slate }
    $ui.StateText.Text = $t.State; $ui.SubText.Text = $t.Sub
    $ui.MainSpeed.Text = $t.Speed; $ui.SpeedSub.Text = $t.SpeedSub; $ui.SpeedSub2.Text = $t.SpeedSub2; $ui.PrefillVal.Text = $t.Pre
    $ui.LinePrompt.Text = $t.LinePrompt; $ui.LineGen.Text = $t.LineGen; $ui.LineExperts.Text = $t.LineExperts; $ui.LineDrafts.Text = $t.LineDrafts
    $ui.LineGpu.Text = $t.LineGpu; $ui.LineSys.Text = $t.LineSys; $ui.LineTotals.Text = $t.LineTotals

    $vals = $null
    if ($null -ne $snap.Hist) { $vals = @($snap.Hist) }
    if ($null -eq $vals -or $vals.Count -lt 2) {
      $cur = 0.0
      if ($null -ne $snap.MainTps) { try { $cur = [double]$snap.MainTps } catch { $cur = 0.0 } }
      $script:Hist.Add($cur)
      while ($script:Hist.Count -gt 60) { $script:Hist.RemoveAt(0) }
      $vals = @($script:Hist)
    }
    if ($null -ne $vals -and $vals.Count -ge 2) {
      $maxV = 1.0
      foreach ($v in $vals) { if ([double]$v -gt $maxV) { $maxV = [double]$v } }
      $pts = New-Object System.Windows.Media.PointCollection
      $w = 354.0; $h = 24.0; $n = $vals.Count
      for ($i = 0; $i -lt $n; $i++) {
        $x = 1.0 + ($w - 2.0) * $i / ($n - 1)
        $y = $h - 2.0 - ([double]$vals[$i] / $maxV) * ($h - 5.0)
        $pts.Add([System.Windows.Point]::new($x, $y))
      }
      $script:Ui.SparkLine.Points = $pts
    }
  } catch {
    try { Add-Content -LiteralPath $script:LogPath -Value ("{0} update error: {1} @ line {2}" -f (Get-Date -Format "o"), $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) -Encoding UTF8 } catch { }
  }
}

$script:Win.Add_Loaded({
  try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $script:Win.Left = $wa.Right - $script:Win.ActualWidth - 8
    $script:Win.Top = $wa.Top + 8
  } catch { }
})
$script:ApiKey = Get-ApiKey
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds($script:IntervalMs)
$script:Timer.Add_Tick({ & $script:Update })
$script:Timer.Start()
& $script:Update
[void]$script:Win.ShowDialog()
$script:Timer.Stop()
