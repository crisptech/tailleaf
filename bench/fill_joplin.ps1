# Fills a scratch Joplin profile with the notes of a folder, through Joplin's own local interface.
param([string]$Exe, [string]$BenchProfile, [string]$Notes)
$ErrorActionPreference = 'Stop'
Add-Type -Path "$PSScriptRoot\HiddenDesktop.cs" -ReferencedAssemblies System.Drawing
New-Item -ItemType Directory -Force "$BenchProfile\data", "$BenchProfile\engine" | Out-Null
# Made up for this scratch profile only.
$token = [guid]::NewGuid().ToString('N')
[IO.File]::WriteAllText("$BenchProfile\data\settings.json", "{`"api.token`":`"$token`",`"clipperServer.autoStart`":true,`"locale`":`"en_GB`",`"autoUpdateEnabled`":false}")
$app = [HiddenApp]::Start($Exe, "--user-data-dir=`"$BenchProfile\engine`" --profile `"$BenchProfile\data`" --no-welcome", (Split-Path $Exe))
try {
  $base = $null; $end = (Get-Date).AddSeconds(40)
  while (-not $base -and (Get-Date) -lt $end) {
    Start-Sleep -Milliseconds 500
    foreach ($port in 41184..41187) { try { if ((Invoke-RestMethod "http://127.0.0.1:$port/ping" -TimeoutSec 1) -match 'JoplinClipperServer') { $base = "http://127.0.0.1:$port"; break } } catch { } }
  }
  if (-not $base) { throw 'Joplin did not answer' }
  $web = New-Object Net.WebClient; $web.Encoding = [Text.Encoding]::UTF8
  $send = { param($path, $body) $web.Headers['Content-Type'] = 'application/json'; $web.UploadString("$base/$path`?token=$token", ($body | ConvertTo-Json -Compress)) | ConvertFrom-Json }
  $folder = & $send 'folders' @{ title = 'Notes' }
  $files = Get-ChildItem $Notes -Filter *.md -File | Sort-Object Name -Descending
  $clock = [Diagnostics.Stopwatch]::StartNew()
  foreach ($f in $files) { & $send 'notes' @{ title = $f.BaseName; body = [IO.File]::ReadAllText($f.FullName); parent_id = $folder.id } | Out-Null }
  $page = 1; $count = 0
  do { $r = Invoke-RestMethod "$base/notes?token=$token&limit=100&page=$page"; $count += $r.items.Count; $page++ } while ($r.has_more)
  "Joplin holds $count notes, filled in $([math]::Round($clock.Elapsed.TotalSeconds)) s"
  $app.Watch(3000, 500)
  $app.Close(10000) | Out-Null
} finally { $app.Dispose() }
