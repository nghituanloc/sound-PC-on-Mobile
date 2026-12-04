#Requires -Version 5.1
<#
.SYNOPSIS
  Fetch/patch SYSVAD + MSBuild x64 Release, đóng gói artifact cài thử (test-signing).
#>
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_utf8.ps1")

$DriverRoot = Split-Path $PSScriptRoot -Parent
$Work = Join-Path $DriverRoot "build\sysvad"
$OutDir = Join-Path $DriverRoot "build\package"
$RepoRoot = Split-Path $DriverRoot -Parent
$LogDir = Join-Path $DriverRoot "build"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

Write-Host "=== SoundsPhone CI build ==="
Write-Host "PSVersion: $($PSVersionTable.PSVersion)"

& (Join-Path $PSScriptRoot "fetch_and_patch.ps1")

function Resolve-MSBuild {
    $cmd = Get-Command msbuild -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $found = & $vswhere -latest -requires Microsoft.Component.MSBuild -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
        if ($found) { return $found }
        $found = & $vswhere -latest -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
        if ($found) { return $found }
    }
    return $null
}

$msbuild = Resolve-MSBuild
if (-not $msbuild) {
    throw "Không tìm thấy MSBuild. Cài VS 2022 + WDK hoặc chạy microsoft/setup-msbuild trên CI."
}
Write-Host "MSBuild: $msbuild"

# Kiểm tra toolset kernel
$toolsetOk = $false
$toolsets = Get-ChildItem "C:\Program Files\Microsoft Visual Studio\2022\*\MSBuild\Microsoft\VC\v*\Platforms\x64\PlatformToolsets\WindowsKernelModeDriver10.0" -ErrorAction SilentlyContinue
if ($toolsets) {
    $toolsetOk = $true
    Write-Host "Kernel toolset: $($toolsets[0].FullName)"
} else {
    Write-Host "WARNING: WindowsKernelModeDriver10.0 chưa thấy — MSBuild có thể báo MSB8020"
}

$commonProps = @(
    "/p:Configuration=Release",
    "/p:Platform=x64",
    "/p:SignMode=Off",
    "/p:DriverSignMode=Off",
    "/p:ApiValidator_Enable=false",
    "/p:InfVerif_Enable=false",
    "/p:SpectreMitigation=",
    "/m",
    "/v:minimal",
    "/nologo",
    "/fl",
    "/flp:logfile=$LogDir\msbuild.log;verbosity=normal"
)

# Build thư viện endpoints rồi driver (tránh APO/ATL trong target package)
$ec = Join-Path $Work "EndpointsCommon\EndpointsCommon.vcxproj"
$driver = Join-Path $Work "TabletAudioSample\TabletAudioSample.vcxproj"
if (-not (Test-Path $ec)) { throw "Thiếu $ec" }
if (-not (Test-Path $driver)) { throw "Thiếu $driver" }

Write-Host "Building EndpointsCommon..."
& $msbuild $ec @commonProps
if ($LASTEXITCODE -ne 0) {
    if (Test-Path "$LogDir\msbuild.log") {
        Write-Host "----- msbuild.log (tail) -----"
        Get-Content "$LogDir\msbuild.log" -Tail 80
    }
    throw "MSBuild EndpointsCommon thất bại với mã $LASTEXITCODE"
}

Write-Host "Building TabletAudioSample (SoundsPhone.sys)..."
& $msbuild $driver @commonProps
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build driver thất bại. Thử KeywordDetector rồi package..."
    $kw = Join-Path $Work "KeywordDetectorAdapter\KeywordDetectorContosoAdapter.vcxproj"
    if (Test-Path $kw) {
        & $msbuild $kw @commonProps
    }
    & $msbuild $driver @commonProps
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path "$LogDir\msbuild.log") {
            Write-Host "----- msbuild.log (tail) -----"
            Get-Content "$LogDir\msbuild.log" -Tail 120
        }
        throw "MSBuild SoundsPhone thất bại với mã $LASTEXITCODE"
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
    Write-Host "Không thấy .sys — liệt kê output:"
    Get-ChildItem $Work -Recurse -Include *.sys,*.inf -ErrorAction SilentlyContinue |
        Select-Object -First 40 FullName
    throw "Không tìm thấy SoundsPhone.sys / TabletAudioSample.sys sau build"
}
$sys = $sysCandidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Copy-Item $sys.FullName (Join-Path $OutDir "SoundsPhone.sys") -Force
Write-Host "SYS: $($sys.FullName)"

$infCandidates = Get-ChildItem $Work -Recurse -Filter "ComponentizedAudioSample.inf" -ErrorAction SilentlyContinue
if (-not $infCandidates) {
    $inx = Join-Path $Work "TabletAudioSample\ComponentizedAudioSample.inx"
    if (Test-Path $inx) {
        Copy-Item $inx (Join-Path $OutDir "ComponentizedAudioSample.inf") -Force
        Write-Host "Cảnh báo: dùng .inx làm INF (chưa stampinf)."
    } else {
        throw "Không tìm thấy ComponentizedAudioSample.inf"
    }
} else {
    $inf = $infCandidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $infOut = Join-Path $OutDir "ComponentizedAudioSample.inf"
    Copy-Item $inf.FullName $infOut -Force
    Write-Host "INF: $($inf.FullName)"
    # Chuẩn hóa INF: bỏ CatalogFile + file SourceDisks thiếu (DLL keyword chưa build)
    $infText = Get-Content $infOut -Raw
    $infText = $infText -replace '(?m)^CatalogFile\s*=\s*.+\r?\n', ''
    $infText = $infText -replace '(?m)^keywordDetectorContosoAdapter\.dll=222\r?\n', ''
    $infText = $infText -replace '(?m)^keyworddetectorcontosoadapter\.dll=SignatureAttributes\.PETrust\r?\n', ''
    $infText = $infText -replace '(?m)^keyworddetectorcontosoadapter\.dll\r?\n', ''
    $infText = $infText -replace 'CopyFiles=SYSVAD_SA\.CopyList,KEYWORDDETECTORCONTOSOADAPTER\.CopyList', 'CopyFiles=SYSVAD_SA.CopyList'
    $infText = $infText -replace 'AddReg=SYSVAD_SA\.AddReg,KEYWORDDETECTORCONTOSOADAPTER\.AddReg', 'AddReg=SYSVAD_SA.AddReg'
    Write-Utf8NoBom -Path $infOut -Value $infText
    Write-Host "Đã chuẩn hóa INF (bỏ DLL keyword / catalog)."
}

$ext = Get-ChildItem $Work -Recurse -Filter "ComponentizedAudioSampleExtension.inf" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($ext) {
    Copy-Item $ext.FullName $OutDir -Force
}

Get-ChildItem $Work -Recurse -Include `
    "KeywordDetectorContosoAdapter.dll","DelayAPO.dll","SwapAPO.dll","KwsAPO.dll","AecAPO.dll" `
    -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Group-Object Name |
    ForEach-Object { Copy-Item $_.Group[0].FullName $OutDir -Force }

$ico = Join-Path $DriverRoot "SoundsPhone.ico"
if (Test-Path $ico) {
    Copy-Item $ico $OutDir -Force
}
Copy-Item (Join-Path $PSScriptRoot "install-local.ps1") $OutDir -Force
Copy-Item (Join-Path $PSScriptRoot "uninstall-local.ps1") $OutDir -Force
Copy-Item (Join-Path $PSScriptRoot "enable-pcm-capture.ps1") $OutDir -Force

$readme = @"
# Sounds Phone driver (CI artifact)

Gói Speakers + Mic (test-signing).

## Cài (Admin PowerShell)

``````powershell
bcdedit /set testsigning on
# Khoi dong lai, roi:
powershell -ExecutionPolicy Bypass -File .\uninstall-local.ps1
powershell -ExecutionPolicy Bypass -File .\install-local.ps1
powershell -ExecutionPolicy Bypass -File .\enable-pcm-capture.ps1
``````

Hardware ID: ROOT\SoundsPhone
Loa: Speakers (Sounds Phone)
Mic: Sounds Phone Mic
Control: \\.\SoundsPhone
"@
Write-Utf8NoBom -Path (Join-Path $OutDir "README.md") -Value $readme

$distDir = Join-Path $RepoRoot "dist"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null
$zip = Join-Path $distDir "SoundsPhone-driver-bin.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $OutDir "*") -DestinationPath $zip -Force

Write-Host ""
Write-Host "OK. Package: $OutDir"
Write-Host "Zip: $zip"
Get-ChildItem $OutDir | Format-Table Name, Length
