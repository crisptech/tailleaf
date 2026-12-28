# Writes Tailleaf.update into a folder: which version there is, what its files must
# look like, and a signature. Installed apps that watch the folder then offer it.
#
#   powershell -File tool\release.ps1    runs this
param(
  [Parameter(Mandatory)][string]$Folder,
  [Parameter(Mandatory)][hashtable]$Files,
  [string]$Key = 'android\key.properties',
  [string]$Version, [int]$Build
)
$ErrorActionPreference = 'Stop'
if (-not $Version) {
  $found = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([\d.]+)\+(\d+)').Matches[0].Groups
  $Version = $found[1].Value; $Build = [int]$found[2].Value
}
$list = [ordered]@{}
foreach ($platform in $Files.Keys | Sort-Object) {
  $file = Get-Item (Join-Path $Folder $Files[$platform])
  $list[$platform] = [ordered]@{ name = $file.Name; size = $file.Length; sha256 = (Get-FileHash $file.FullName).Hash.ToLower() }
}
$values = [ordered]@{ app = 'tailleaf'; version = $Version; build = $Build; files = $list } | ConvertTo-Json -Compress -Depth 5

$java = @("$env:JAVA_HOME\bin\java.exe", "$env:ProgramFiles\Android\Android Studio\jbr\bin\java.exe") |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $java) { throw 'Java was not found. Android Studio brings it.' }
New-Item -ItemType Directory -Force build | Out-Null
[IO.File]::WriteAllText("$PWD\build\update.json", $values)
& $java tool\SignUpdate.java $Key build\update.json (Join-Path $Folder 'Tailleaf.update')
if ($LASTEXITCODE) { throw 'The update could not be signed.' }
