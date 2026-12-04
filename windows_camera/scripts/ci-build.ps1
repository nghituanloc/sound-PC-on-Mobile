#Requires -Version 5.1
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_utf8.ps1")
. (Join-Path $PSScriptRoot "fetch_and_patch.ps1")

$CamRoot = Split-Path $PSScriptRoot -Parent
$Work = Join-Path $CamRoot "build\avscamera"
$OutDir = Join-Path $CamRoot "build\package"
$RepoRoot = Split-Path $CamRoot -Parent
$LogDir = Join-Path $CamRoot "build"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

function Resolve-MSBuild {
    $cmd = Get-Command msbuild -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $found = & $vswhere -latest -requires Microsoft.Component.MSBuild -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
        if ($found) { return $found }
    }
    return $null
}

$msbuild = Resolve-MSBuild
if (-not $msbuild) { throw "Không tìm thấy MSBuild" }
Write-Host "MSBuild: $msbuild"

$commonProps = @(
    "/p:Configuration=Release",
    "/p:Platform=x64",
    "/p:SignMode=Off",
    "/p:DriverSignMode=Off",
    "/p:ApiValidator_Enable=false",
    "/p:InfVerif_Enable=false",
    "/p:SpectreMitigation=",
    "/m", "/v:minimal", "/nologo",
    "/fl", "/flp:logfile=$LogDir\msbuild-cam.log;verbosity=normal"
)

# Không build Package (Inf2Cat dễ fail vì rename) — chỉ sys + DMFT
$sysProj = Join-Path $Work "sys\AvsCamera.vcxproj"
$dmftProj = Join-Path $Work "DMFT\AvsCameraDMFT.vcxproj"
if (-not (Test-Path $sysProj)) { throw "Thiếu $sysProj" }

Write-Host "Building DMFT..."
if (Test-Path $dmftProj) {
    & $msbuild $dmftProj @commonProps
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path "$LogDir\msbuild-cam.log") { Get-Content "$LogDir\msbuild-cam.log" -Tail 60 }
        throw "MSBuild DMFT thất bại $LASTEXITCODE"
    }
}

Write-Host "Building SoundsPhoneCam.sys..."
& $msbuild $sysProj @commonProps
if ($LASTEXITCODE -ne 0) {
    if (Test-Path "$LogDir\msbuild-cam.log") { Get-Content "$LogDir\msbuild-cam.log" -Tail 80 }
    throw "MSBuild camera sys thất bại $LASTEXITCODE"
}

if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$sys = Get-ChildItem $Work -Recurse -Filter "SoundsPhoneCam.sys" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $sys) {
    $sys = Get-ChildItem $Work -Recurse -Filter "AvsCamera.sys" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if (-not $sys) { throw "Không tìm thấy SoundsPhoneCam.sys / AvsCamera.sys" }
Copy-Item $sys.FullName (Join-Path $OutDir "SoundsPhoneCam.sys") -Force
Write-Host "SYS: $($sys.FullName)"

$dll = @(
    Get-ChildItem $Work -Recurse -Filter "SoundsPhoneCamDMFT.dll" -ErrorAction SilentlyContinue
    Get-ChildItem $Work -Recurse -Filter "AvsCameraDMFT.dll" -ErrorAction SilentlyContinue
) | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($dll) {
    Copy-Item $dll.FullName (Join-Path $OutDir "SoundsPhoneCamDMFT.dll") -Force
    Write-Host "DMFT: $($dll.FullName)"
} else {
    Write-Host "Cảnh báo: không có DMFT.dll — INF sẽ bỏ CopyDMFT"
}

# Ưu tiên INF đã stamp từ build sys
$inf = Get-ChildItem $Work -Recurse -Include "avscamera.inf","AvsCamera.inf","SoundsPhoneCam.inf" -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\(x64|Release)\\' } |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $inf) {
    $inf = Get-ChildItem $Work -Recurse -Filter "avscamera.inx" -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (-not $inf) { throw "Không tìm thấy INF camera" }

$infText = Get-Content $inf.FullName -Raw
$infText = $infText -replace '(?m)^Catalog[Ff]ile\s*=\s*.+\r?\n', ''
$infText = $infText -replace 'AvsCamera\.sys', 'SoundsPhoneCam.sys'
$infText = $infText -replace 'AvsCameraDMFT\.dll', 'SoundsPhoneCamDMFT.dll'
$infText = $infText -replace '%13%\\AvsCamera\.sys', '%13%\SoundsPhoneCam.sys'
$infText = $infText -replace '%13%\\AvsCameraDMFT\.dll', '%13%\SoundsPhoneCamDMFT.dll'

if (-not (Test-Path (Join-Path $OutDir "SoundsPhoneCamDMFT.dll"))) {
    # Gỡ DMFT khỏi INF nếu không có file
    $infText = $infText -replace '(?m)^SoundsPhoneCamDMFT\.dll=1\s*\r?\n', ''
    $infText = $infText -replace '(?m)^SoundsPhoneCamDMFT\.dll\s*\r?\n', ''
    $infText = $infText -replace ',\s*AvsCamera\.CopyDMFT', ''
    $infText = $infText -replace ',\s*AvsCamera\.CopyDMFT', ''
    $infText = $infText -replace 'CopyFiles=AvsCamera\.CopySys,\s*AvsCamera\.CopyDMFT', 'CopyFiles=AvsCamera.CopySys'
    $infText = $infText -replace 'CopyFiles=AvsCamera\.CopySys,AvsCamera\.CopyDMFT', 'CopyFiles=AvsCamera.CopySys'
}

Write-Utf8NoBom -Path (Join-Path $OutDir "SoundsPhoneCam.inf") -Value $infText
Write-Host "INF: $($inf.FullName) → SoundsPhoneCam.inf"

Copy-Item (Join-Path $PSScriptRoot "install-local.ps1") $OutDir -Force
$readme = @"
# Sounds Phone Cam (CI)

1. bcdedit /set testsigning on → reboot
2. powershell -ExecutionPolicy Bypass -File .\install-local.ps1
3. Settings → Bluetooth & devices → Cameras → Sounds Phone Cam

Bản đầu có thể hiện hình mẫu; Host preview vẫn dùng shared memory.
"@
Write-Utf8NoBom -Path (Join-Path $OutDir "README.md") -Value $readme

$dist = Join-Path $RepoRoot "dist"
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$zip = Join-Path $dist "SoundsPhoneCam-driver-bin.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zip -Force
Write-Host "OK: $OutDir"
Get-ChildItem $OutDir | Format-Table Name, Length
