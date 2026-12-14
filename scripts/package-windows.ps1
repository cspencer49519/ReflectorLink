# Builds the Win32 app (release) and packs dist\ReflectorLink-$env:VERSION-windows-x64.zip with the Swift runtime
# DLLs and the Visual C++ runtime next to the executable.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

$version = if ($env:VERSION) { $env:VERSION } else { 'dev' }
swift build -c release --product ReflectorLink
if ($LASTEXITCODE -ne 0) { throw 'swift build failed' }
$bin = (swift build -c release --show-bin-path).Trim()

$name = "ReflectorLink-$version-windows-x64"
$stage = Join-Path 'dist' $name
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item (Join-Path $bin 'ReflectorLink.exe') $stage

# Swift runtime: every DLL in the directory that holds swiftCore.dll (Foundation, Dispatch, ICU, …).
$core = (Get-Command swiftCore.dll -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $core) { $core = (where.exe swiftCore.dll | Select-Object -First 1) }
if (-not $core) { throw 'swiftCore.dll not found on PATH' }
$runtime = Split-Path $core
Write-Host "Swift runtime: $runtime"
Copy-Item (Join-Path $runtime '*.dll') $stage

# Visual C++ runtime (app-local copy; most PCs already have it).
foreach ($dll in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
  $p = Join-Path $env:SystemRoot "System32\$dll"
  if (Test-Path $p) { Copy-Item $p $stage }
}

if (Test-Path 'Resources\en_us.ambe') { Copy-Item 'Resources\en_us.ambe' $stage }
Copy-Item 'LICENCE', 'README.md' $stage

$zip = Join-Path 'dist' "$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
Write-Host "Packed $zip"
