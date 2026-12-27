# Start time, memory and size of each app on the same notes, one round after the other.
# Nothing appears on the screen. Every app gets a scratch profile; real ones are never used.
#   powershell -File bench\apps.ps1 -Rounds 10 -Out bench\results\<date>-apps-windows.jsonl
param([int]$Rounds = 10, [string]$Out, [string]$Pictures, [string]$Only = 'tailleaf,obsidian,joplin')
$ErrorActionPreference = 'Stop'
Add-Type -Path "$PSScriptRoot\HiddenDesktop.cs" -ReferencedAssemblies System.Drawing
$root = Split-Path $PSScriptRoot; $work = "$PSScriptRoot\work\apps"; $programs = "$env:LOCALAPPDATA\Programs"
$env:TAILLEAF_VAULT_DIR = "$work\tailleaf-1000"; $env:TAILLEAF_OFFSCREEN = '1'
$apps = @(
  @{ Name = 'tailleaf'; Exe = "$root\build\windows\x64\runner\Release\tailleaf.exe"; Args = ''; Ms = 4000; Hidden = $false },
  @{ Name = 'obsidian'; Exe = "$programs\Obsidian\Obsidian.exe"; Args = "--user-data-dir=`"$work\obsidian-profile`""; Ms = 5000; Hidden = $true },
  @{ Name = 'joplin'; Exe = "$programs\Joplin\Joplin.exe"; Args = "--user-data-dir=`"$work\joplin-1000\engine`" --profile `"$work\joplin-1000\data`" --no-welcome"; Ms = 7000; Hidden = $true },
  # Without an account Notion only shows its sign-in page.
  @{ Name = 'notion'; Exe = "$programs\Notion\Notion.exe"; Args = "--user-data-dir=`"$work\notion-profile`""; Ms = 9000; Hidden = $true }
) | Where-Object { $Only.Split(',') -contains $_.Name }
if (-not $apps) { throw "No such app: $Only" }

function Get-Memory([int[]]$Ids) {
  $all = Get-CimInstance Win32_PerfRawData_PerfProc_Process -Property IDProcess, WorkingSetPrivate, WorkingSet
  $mine = $all | Where-Object { $Ids -contains [int]$_.IDProcess -and $_.IDProcess -ne 0 }
  [math]::Round(($mine | Measure-Object WorkingSetPrivate -Sum).Sum / 1MB, 1)
}

$rows = foreach ($round in 0..$Rounds) {
  # Another order each time, so no app always follows the same one.
  foreach ($a in ($apps | Sort-Object { Get-Random -SetSeed (1000 * $round + $_.Name.Length * 7 + [int]$_.Name[0]) })) {
    $busy = [math]::Round((Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime)
    $app = [HiddenApp]::Start($a.Exe, $a.Args, (Split-Path $a.Exe), $a.Hidden)
    try {
      $app.Watch($a.Ms, 25)
      $row = [ordered]@{ app = $a.Name; version = (Get-Item $a.Exe).VersionInfo.ProductVersion; round = $round; notes = 1000
        window_ms = [math]::Round($app.FirstWindowMs); ready_ms = [math]::Round($app.ReadyMs(0.01)); cpu_ms = [math]::Round($app.CpuMs())
        watched_ms = $a.Ms; pictures = $app.Samples.Count; shades = $app.Shades(); processes = $app.Processes().Count
        memory_mb = (Get-Memory $app.Processes()); pc_busy_percent = $busy }
      if ($Pictures -and $round -eq $Rounds) { $app.SavePicture("$Pictures-$($a.Name).png") }
      $row.closed = $app.Close(6000)
    } finally { $app.Dispose() }
    # Round 0 only fills the disk cache.
    if ($round -gt 0) { [pscustomobject]$row; if ($Out) { Add-Content -Encoding ascii -Path $Out -Value ($row | ConvertTo-Json -Compress) } }
    Start-Sleep -Milliseconds 400
  }
}

function Get-Median($v) { $s = @($v | Sort-Object); $n = $s.Count; if ($n % 2) { $s[($n - 1) / 2] } else { ($s[$n / 2 - 1] + $s[$n / 2]) / 2 } }
foreach ($g in $rows | Group-Object app) {
  $exe = ($apps | Where-Object { $_.Name -eq $g.Name }).Exe
  $size = [math]::Round((Get-ChildItem (Split-Path $exe) -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
  $r = $g.Group.ready_ms
  "{0,-9} ready {1,6:N0} ms ({2:N0} to {3:N0})  cpu {4,6:N0} ms  memory {5,6:N0} MB in {6} processes  size {7,6:N1} MB  valid {8}/{9}  pc busy {10:N0}%" -f $g.Name, (Get-Median $r), ($r | Measure-Object -Minimum).Minimum, ($r | Measure-Object -Maximum).Maximum, (Get-Median $g.Group.cpu_ms), (Get-Median $g.Group.memory_mb), (Get-Median $g.Group.processes), $size, @($g.Group | Where-Object { $_.shades -gt 30 -and $_.ready_ms -gt 0 -and $_.ready_ms -lt $_.watched_ms - 800 }).Count, $g.Count, (Get-Median $g.Group.pc_busy_percent)
}
