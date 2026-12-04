#Requires -Version 5.1
<#
.SYNOPSIS
  Clone AvsCamera sample, brand thành Sounds Phone Cam (1 camera).
#>
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_utf8.ps1")

$CamRoot = Split-Path $PSScriptRoot -Parent
$SamplesRepo = Join-Path $CamRoot "build\Windows-driver-samples"
$Work = Join-Path $CamRoot "build\avscamera"

Write-Host "SoundsPhoneCam: chuẩn bị AvsCamera..."
New-Item -ItemType Directory -Force -Path (Join-Path $CamRoot "build") | Out-Null

if (-not (Test-Path $SamplesRepo)) {
    git clone --depth 1 --filter=blob:none --sparse https://github.com/microsoft/Windows-driver-samples.git $SamplesRepo
    Push-Location $SamplesRepo
    git sparse-checkout set avstream/avscamera
    Pop-Location
}

if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
Copy-Item -Recurse (Join-Path $SamplesRepo "avstream\avscamera") $Work
Copy-Item (Join-Path $CamRoot "include\SoundsPhoneCamShared.h") (Join-Path $Work "SoundsPhoneCamShared.h") -Force

# Brand INF + chỉ 1 camera (Rear → Sounds Phone Cam)
Get-ChildItem $Work -Filter *.inx -Recurse | ForEach-Object {
    $inf = Get-Content $_.FullName -Raw
    $inf2 = $inf `
        -replace 'TODO-Set-Provider', 'Sounds' `
        -replace 'TODO-Set-Manufacturer', 'Sounds' `
        -replace 'AvsCamera\.sys', 'SoundsPhoneCam.sys' `
        -replace 'AvsCameraDMFT\.dll', 'SoundsPhoneCamDMFT.dll' `
        -replace 'AvsCamera\.cat', 'SoundsPhoneCam.cat' `
        -replace 'Root\\AvsCamera', 'ROOT\SoundsPhoneCam' `
        -replace 'AddService=AvsCamera,', 'AddService=SoundsPhoneCam,' `
        -replace 'AddService=AvsCamera,', 'AddService=SoundsPhoneCam,' `
        -replace '\[AvsCamera\.ServiceInstall\]', '[SoundsPhoneCam.ServiceInstall]' `
        -replace 'AddService=AvsCamera, 0x00000002, AvsCamera\.ServiceInstall', 'AddService=SoundsPhoneCam, 0x00000002, SoundsPhoneCam.ServiceInstall' `
        -replace 'A/V Stream Sample Camera', 'Sounds Phone Cam' `
        -replace 'AvsCamera RFC', 'Sounds Phone Cam' `
        -replace 'AvsCamera FFC', 'Sounds Phone Cam Front' `
        -replace 'AvsCamera Disk', 'Sounds Phone Cam Disk' `
        -replace 'DisplayName=%AvsCamera\.DeviceDesc%', 'DisplayName=%AvsCamera.DeviceDesc%'

    # Chỉ giữ Rear camera interface
    $inf2 = $inf2 -replace '(?m)^AddInterface=%KSCATEGORY_VIDEO_CAMERA%,%AvsCamera_FrontFilterName%,FrontCameraInterface\.NT,\s*\r?\n', ''

    # Service binary name
    $inf2 = $inf2 -replace 'ServiceBinary=%13%\\AvsCamera\.sys', 'ServiceBinary=%13%\SoundsPhoneCam.sys'
    $inf2 = $inf2 -replace 'ServiceBinary=%13%\\SoundsPhoneCam\.sys', 'ServiceBinary=%13%\SoundsPhoneCam.sys'

    # Fix service section if still named AvsCamera.Services
    $inf2 = $inf2 -replace 'AddService=AvsCamera,', 'AddService=SoundsPhoneCam,'
    $inf2 = $inf2 -replace 'AvsCamera\.ServiceInstall', 'SoundsPhoneCam.ServiceInstall'

    Write-Utf8NoBom -Path $_.FullName -Value $inf2
    Write-Host "Đã brand $($_.Name)"
}

# TargetName SoundsPhoneCam + DMFT
$vcx = Join-Path $Work "sys\AvsCamera.vcxproj"
if (Test-Path $vcx) {
    $c = Get-Content $vcx -Raw
    $c = $c -replace '<TargetName>AvsCamera</TargetName>', '<TargetName>SoundsPhoneCam</TargetName>'
    if ($c -notmatch '<TargetName>SoundsPhoneCam</TargetName>') {
        $c = $c -replace '(</PropertyGroup>\s*<ItemDefinitionGroup)', "  <PropertyGroup><TargetName>SoundsPhoneCam</TargetName></PropertyGroup>`r`n`$1"
    }
    Write-Utf8NoBom -Path $vcx -Value $c
    Write-Host "Đã đặt TargetName=SoundsPhoneCam"
}

$dmftVcx = Join-Path $Work "DMFT\AvsCameraDMFT.vcxproj"
if (Test-Path $dmftVcx) {
    $d = Get-Content $dmftVcx -Raw
    $d = $d -replace '<TargetName>AvsCameraDMFT</TargetName>', '<TargetName>SoundsPhoneCamDMFT</TargetName>'
    if ($d -notmatch '<TargetName>SoundsPhoneCamDMFT</TargetName>') {
        $d = $d -replace '(</PropertyGroup>\s*<ItemDefinitionGroup)', "  <PropertyGroup><TargetName>SoundsPhoneCamDMFT</TargetName></PropertyGroup>`r`n`$1"
    }
    # INF/MFT AddReg có thể vẫn trỏ AvsCameraDMFT.dll — đã đổi trong .inx
    Write-Utf8NoBom -Path $dmftVcx -Value $d
    Write-Host "Đã đặt TargetName=SoundsPhoneCamDMFT"
}

Write-Host "Xong. Nguồn: $Work"
Write-Host "Lưu ý: bản đầu hiện hình mẫu AvsCamera; ghép shared memory Host là bước tiếp."
