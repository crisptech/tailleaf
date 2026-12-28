# Builds what gets released, into dist\: the Windows installer, the Android app, and
# Tailleaf.update, by which installed apps notice them. It is written last.
#
#   powershell -File tool\release.ps1
#
# Needs Flutter, Visual Studio with C++, the Android NDK, Git, Inno Setup 6 or 7, and for an Android app
# that can update released ones, android\key.properties with the signing key. The
# same key signs Tailleaf.update, with the Java of Android Studio.
param([string]$Flutter = 'C:\src\flutter\bin\flutter.bat')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Push-Location $root
try {
  $version = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([\d.]+)').Matches[0].Groups[1].Value
  if (-not (Test-Path android\key.properties)) { Write-Warning 'No signing key: the Android app gets a debug key.' }

  # Only for measurements: the app with its own id and storage.
  $env:TAILLEAF_TEST_APP = $null
  # Old libraries would stay in the folder, and the installer takes all of it.
  $built = Join-Path $root 'build\windows\x64\runner\Release'
  if (Test-Path $built) { Remove-Item $built -Recurse -Force }
  & $Flutter build windows --release --no-pub
  if ($LASTEXITCODE) { throw 'The Windows build failed.' }
  # libsodium is built with make and a shell: the ones of the Android NDK and of Git.
  $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\Sdk" }
  $make = Get-ChildItem "$sdk\ndk\*\prebuilt\windows-x86_64\bin\make.exe" | Sort-Object FullName | Select-Object -Last 1
  if (-not $make) { throw 'The Android NDK was not found.' }
  $env:PATH = "$($make.DirectoryName);$env:ProgramFiles\Git\bin;$env:PATH"
  & $Flutter build apk --release --no-pub --split-per-abi --target-platform android-arm64
  if ($LASTEXITCODE) { throw 'The Android build failed.' }

  # The parts of the Visual C++ runtime that the app needs, so that nothing else
  # has to be installed.
  $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
  $studio = & $vswhere -latest -products * -property installationPath
  $crt = Get-ChildItem "$studio\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1
  New-Item -ItemType Directory -Force build\runtime, dist | Out-Null
  foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    Copy-Item (Join-Path $crt.FullName $dll) build\runtime\ -Force
  }

  $iscc = @(
    foreach ($base in "$env:LOCALAPPDATA\Programs", $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
      foreach ($n in 7, 6) { "$base\Inno Setup $n\ISCC.exe" }
    }
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $iscc) { throw 'Inno Setup was not found.' }
  & $iscc /Qp "/DVersion=$version" windows\installer.iss
  if ($LASTEXITCODE) { throw 'The installer could not be made.' }
  Copy-Item build\app\outputs\flutter-apk\app-arm64-v8a-release.apk "dist\Tailleaf-$version.apk" -Force

  if (Test-Path android\key.properties) {
    & "$PSScriptRoot\sign_update.ps1" -Folder dist -Files @{
      windows_x64 = "Tailleaf-$version-setup.exe"; android_arm64 = "Tailleaf-$version.apk"
    }
    & (Join-Path (Split-Path $Flutter) 'dart.bat') run tool\check_update.dart dist
    if ($LASTEXITCODE) { throw 'Installed apps would refuse this update.' }
  }

  Get-ChildItem dist | ForEach-Object {
    '{0,-32} {1,6:N1} MB  {2}' -f $_.Name, ($_.Length / 1MB), (Get-FileHash $_.FullName).Hash.ToLower()
  }
} finally {
  Pop-Location
}
