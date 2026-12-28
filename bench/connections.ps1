# Which addresses each app talks to while it is open with a note, all apps at the same time.
# Tailleaf is paired and syncs over the real Tailscale address the whole time: every 10 s a note
# changes on each side. Nothing appears on the screen, every app gets a scratch profile.
#   powershell -File bench\connections.ps1 -Minutes 10 -Out bench\results\<date>-connections-windows.jsonl
param([double]$Minutes = 10, [string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -Path "$PSScriptRoot\HiddenDesktop.cs" -ReferencedAssemblies System.Drawing
Add-Type -Path "$PSScriptRoot\Connections.cs"
$root = Split-Path $PSScriptRoot; $work = "$PSScriptRoot\work\apps"; $programs = "$env:LOCALAPPDATA\Programs"
$logs = "$PSScriptRoot\work\connections"; New-Item -ItemType Directory -Force $logs | Out-Null
$dart = if ($env:FLUTTER_ROOT) { "$env:FLUTTER_ROOT\bin\cache\dart-sdk\bin\dart.exe" } else { 'C:\src\flutter\bin\cache\dart-sdk\bin\dart.exe' }
$mine = "$work\net-app"; $theirs = "$work\net-peer"
Set-Location $root

# Two fresh folders, paired with each other.
foreach ($folder in $mine, $theirs) { if (Test-Path $folder) { Remove-Item -Recurse -Force $folder } }
New-Item -ItemType Directory $mine, $theirs | Out-Null
Copy-Item "$work\tailleaf-1000\*.md" $mine
$ErrorActionPreference = 'Continue'; & $dart run bench/pair_on_pc.dart $mine $theirs; if ($LASTEXITCODE) { throw 'Pairing failed' }; $ErrorActionPreference = 'Stop'

$env:TAILLEAF_VAULT_DIR = $mine; $env:TAILLEAF_OFFSCREEN = '1'
$apps = @(
  @{ Name = 'tailleaf'; Exe = "$root\build\windows\x64\runner\Release\tailleaf.exe"; Args = ''; Hidden = $false },
  @{ Name = 'obsidian'; Exe = "$programs\Obsidian\Obsidian.exe"; Args = "--user-data-dir=`"$work\obsidian-profile`""; Hidden = $true },
  @{ Name = 'joplin'; Exe = "$programs\Joplin\Joplin.exe"; Args = "--user-data-dir=`"$work\joplin-1000\engine`" --profile `"$work\joplin-1000\data`" --no-welcome"; Hidden = $true },
  # Without an account Notion only shows its sign-in page.
  @{ Name = 'notion'; Exe = "$programs\Notion\Notion.exe"; Args = "--user-data-dir=`"$work\notion-profile`""; Hidden = $true }
)
function Get-Place([string]$Address) {
  $ip = [Net.IPAddress]::Parse($Address); if ($ip.IsIPv4MappedToIPv6) { $ip = $ip.MapToIPv4() }
  $b = $ip.GetAddressBytes()
  if ([Net.IPAddress]::IsLoopback($ip) -or $ip.ToString() -in '0.0.0.0', '::') { return 'here' }
  if ($b.Length -eq 4 -and $b[0] -eq 100 -and ($b[1] -band 0xC0) -eq 64) { return 'tailnet' }
  if ($ip.ToString().StartsWith('fd7a:115c:a1e0:')) { return 'tailnet' }
  return 'outside'
}

$peer = New-Object Diagnostics.ProcessStartInfo $dart, "run bench/sync_peer.dart `"$theirs`""
$peer.UseShellExecute = $false; $peer.RedirectStandardInput = $true; $peer.RedirectStandardOutput = $true; $peer.CreateNoWindow = $true
$peer.WorkingDirectory = $root
$peer.EnvironmentVariables.Remove('TAILLEAF_VAULT_DIR')
$other = [Diagnostics.Process]::Start($peer); $null = $other.StandardOutput.ReadToEndAsync()
$running = @()
try {
  foreach ($a in $apps) {
    $log = "$logs\$($a.Name).netlog"; if (Test-Path $log) { Remove-Item $log }
    # The engine of the others writes down which hosts it asks for.
    $extra = if ($a.Name -eq 'tailleaf') { '' } else { " --log-net-log=`"$log`"" }
    $running += [pscustomobject]@{ Name = $a.Name; Log = $log; Version = (Get-Item $a.Exe).VersionInfo.ProductVersion; Outside = @{}; Tailnet = @{}
      App = [HiddenApp]::Start($a.Exe, $a.Args + $extra, (Split-Path $a.Exe), $a.Hidden) }
  }
  $clock = [Diagnostics.Stopwatch]::StartNew(); $looks = 0; $edits = 0; $slowest = 0.0; $last = 0.0
  while ($clock.Elapsed.TotalMinutes -lt $Minutes) {
    foreach ($r in $running) {
      $ids = New-Object 'Collections.Generic.HashSet[int]'; $r.App.Processes() | ForEach-Object { $null = $ids.Add($_) }
      foreach ($c in [Connections]::Now($ids)) {
        $id, $address, $port = $c.Split(' ')
        switch (Get-Place $address) { 'outside' { $r.Outside["$address $port"] = 1 } 'tailnet' { $r.Tailnet["$address $port"] = 1 } }
      }
    }
    $looks++
    if ($clock.Elapsed.TotalSeconds -gt 15 + 10 * $edits -and $clock.Elapsed.TotalMinutes -lt $Minutes - 0.15) {
      $edits++
      [IO.File]::AppendAllText("$mine\Note 00001.md", "`nChange $edits here")
      [IO.File]::AppendAllText("$theirs\Note 00002.md", "`nChange $edits there")
    }
    $now = $clock.Elapsed.TotalMilliseconds; $slowest = [math]::Max($slowest, $now - $last); $last = $now
    Start-Sleep -Milliseconds 15
  }
  $alive = @{}; foreach ($r in $running) { $alive[$r.Name] = $r.App.Processes().Count }
  $r = $running[0]; $r.App.Watch(500, 100); foreach ($x in $running[1..3]) { $x.App.Watch(300, 100) }
  foreach ($x in $running) { $x.App.SavePicture("$logs\$($x.Name).png"); $null = $x.App.Close(6000) }
} finally {
  foreach ($r in $running) { $r.App.Dispose() }
  if (-not $other.HasExited) { $other.StandardInput.WriteLine('q'); if (-not $other.WaitForExit(8000)) { Stop-Process -Id $other.Id } }
}
$same = 0; foreach ($n in 'Note 00001.md', 'Note 00002.md') {
  $t = [IO.File]::ReadAllText("$mine\$n"); if ($t -eq [IO.File]::ReadAllText("$theirs\$n") -and $t.Contains("Change $edits ")) { $same++ } }
foreach ($r in $running) {
  $hosts = @(); if (Test-Path $r.Log) {
    $text = [IO.File]::ReadAllText($r.Log)
    $hosts = @([regex]::Matches($text, '"url":"(?:https?|wss?)://([^/":]+)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^(localhost|127\.|\[)' } | Sort-Object -Unique) }
  $row = [ordered]@{ app = $r.Name; version = $r.Version; minutes = $Minutes; looks = $looks; longest_gap_ms = [math]::Round($slowest); processes_at_end = $alive[$r.Name]
    outside = $r.Outside.Count; outside_addresses = @($r.Outside.Keys | ForEach-Object { $_.Split(' ')[0] } | Sort-Object -Unique).Count; hosts = $hosts
    tailnet_connections = $r.Tailnet.Count }
  if ($r.Name -eq 'tailleaf') { $row.changes_each_way = $edits; $row.changed_notes_the_same = "$same of 2" }
  if ($Out) { Add-Content -Encoding ascii -Path $Out -Value ($row | ConvertTo-Json -Compress) }
  "{0,-9} outside {1,3} connections to {2,3} addresses  tailnet {3}  hosts: {4}" -f $r.Name, $r.Outside.Count, $row.outside_addresses, $r.Tailnet.Count, ($hosts -join ', ')
}
"$looks looks, longest gap $([math]::Round($slowest)) ms, $edits changes each way, changed notes the same on both: $same of 2"
