#Requires -Version 5.1
<#
.SYNOPSIS
  Fetch/patch SYSVAD + MSBuild x64 Release, đóng gói artifact cài thử (test-signing).
#>
$ErrorActionPreference = "Stop"
$DriverRoot = Split-Path $PSScriptRoot -Parent
$Work = Join-Path $DriverRoot "build\sysvad"
$OutDir = Join-Path $DriverRoot "build\package"
$RepoRoot = Split-Path $DriverRoot -Parent

Write-Host "=== SoundsPhone CI build ==="

& (Join-Path $PSScriptRoot "fetch_and_patch.ps1")

# Đảm bảo MSBuild trong PATH (Developer PowerShell / GHA setup-msbuild)
$msbuild = Get-Command msbuild -ErrorAction SilentlyContinue
if (-not $msbuild) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vsPath = & $vswhere -latest -requires Microsoft.Component.MSBuild -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
        if ($vsPath) {
            Set-Alias -Name msbuild -Value $vsPath -Scope Script
            $msbuild = Get-Command msbuild
        }
    }
}
if (-not $msbuild) {
    throw "Không tìm thấy MSBuild. Cài VS 2022 + WDK hoặc chạy microsoft/setup-msbuild trên CI."
}

$sln = Join-Path $Work "sysvad.sln"
if (-not (Test-Path $sln)) {
    throw "Thiếu solution: $sln"
}

Write-Host "MSBuild: $($msbuild.Source)"
Write-Host "Building Package | Release | x64 ..."

$buildArgs = @(
    $sln,
    "/t:package",
    "/p:Configuration=Release",
    "/p:Platform=x64",
    "/p:SignMode=Off",
    "/p:DriverSignMode=Off",
    "/p:ApiValidator_Enable=false",
    "/m",
    "/v:minimal",
    "/nologo"
)

& msbuild @buildArgs
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build package thất bại (exit $LASTEXITCODE). Thử TabletAudioSample..."
    $vcx = Join-Path $Work "TabletAudioSample\TabletAudioSample.vcxproj"
    & msbuild $vcx "/p:Configuration=Release" "/p:Platform=x64" "/p:SignMode=Off" "/p:ApiValidator_Enable=false" "/m" "/v:minimal" "/nologo"
    if ($LASTEXITCODE -ne 0) {
        throw "MSBuild thất bại với mã $LASTEXITCODE"
    }
}

# Thu thập .sys / .inf
if (Test-Path $OutDir) {
    Remove-Item -Recurse -Force $OutDir
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$sysCandidates = @(
    Get-ChildItem $Work -Recurse -Filter "SoundsPhone.sys" -ErrorAction SilentlyContinue
    Get-ChildItem $Work -Recurse -Filter "TabletAudioSample.sys" -ErrorAction SilentlyContinue
)
if (-not $sysCandidates -or $sysCandidates.Count -eq 0) {
    throw "Không tìm thấy SoundsPhone.sys / TabletAudioSample.sys sau build"
}
$sys = $sysCandidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Copy-Item $sys.FullName (Join-Path $OutDir "SoundsPhone.sys") -Force
Write-Host "SYS: $($sys.FullName)"

# INF đã stamp từ .inx
$infCandidates = Get-ChildItem $Work -Recurse -Filter "ComponentizedAudioSample.inf" -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\(x64|amd64|Release|package)\\' -or $_.DirectoryName -match 'package' }
if (-not $infCandidates) {
    $infCandidates = Get-ChildItem $Work -Recurse -Filter "ComponentizedAudioSample.inf" -ErrorAction SilentlyContinue
}
if (-not $infCandidates) {
    # Fallback: copy .inx đã brand (chưa stamp ARCH) — vẫn hữu ích kèm hướng dẫn
    $inx = Join-Path $Work "TabletAudioSample\ComponentizedAudioSample.inx"
    if (Test-Path $inx) {
        Copy-Item $inx (Join-Path $OutDir "ComponentizedAudioSample.inf") -Force
        Write-Host "Cảnh báo: dùng .inx làm INF (chưa stampinf)."
    } else {
        throw "Không tìm thấy ComponentizedAudioSample.inf"
    }
} else {
    $inf = $infCandidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    Copy-Item $inf.FullName (Join-Path $OutDir "ComponentizedAudioSample.inf") -Force
    Write-Host "INF: $($inf.FullName)"
}

# Extension INF (tuỳ chọn)
$ext = Get-ChildItem $Work -Recurse -Filter "ComponentizedAudioSampleExtension.inf" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($ext) {
    Copy-Item $ext.FullName $OutDir -Force
}

# DLL phụ thuộc package (nếu có)
Get-ChildItem $Work -Recurse -Include `
    "KeywordDetectorContosoAdapter.dll","DelayAPO.dll","SwapAPO.dll","KwsAPO.dll","AecAPO.dll" `
    -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Group-Object Name |
    ForEach-Object { Copy-Item $_.Group[0].FullName $OutDir -Force }

# Icon + scripts cài đặt + README
$ico = Join-Path $DriverRoot "SoundsPhone.ico"
if (Test-Path $ico) {
    Copy-Item $ico $OutDir -Force
}
Copy-Item (Join-Path $PSScriptRoot "install-local.ps1") $OutDir -Force

$readme = @"
# Sounds Phone driver (CI artifact)

Gói build từ SYSVAD + overlay Sounds (test-signing).

## Cài trên máy bạn (Admin PowerShell)

``````powershell
bcdedit /set testsigning on
# Khởi động lại máy, rồi:
cd <thư mục giải nén artifact>
powershell -ExecutionPolicy Bypass -File .\install-local.ps1
``````

Hardware ID: ROOT\SoundsPhone
Endpoint loa: Sounds Phone
Endpoint mic: Sounds Phone Mic
Control: \\.\SoundsPhone

Host có thể dùng WASAPI loopback trên "Sounds Phone" nếu IOCTL chưa sẵn sàng.
"@
Set-Content -Path (Join-Path $OutDir "README.md") -Value $readme -Encoding UTF8

# Zip vào dist/
$distDir = Join-Path $RepoRoot "dist"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null
$zip = Join-Path $distDir "SoundsPhone-driver-bin.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zip -Force

Write-Host ""
Write-Host "OK. Package: $OutDir"
Write-Host "Zip: $zip"
Get-ChildItem $OutDir | Format-Table Name, Length
