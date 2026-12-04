#Requires -Version 5.1
<#
.SYNOPSIS
  Clone Microsoft SYSVAD sample and overlay Sounds Phone hooks.
.NOTES
  Cần Git, Visual Studio 2022 + WDK. Chạy trong Developer PowerShell nếu build ngay sau đó.
#>
$ErrorActionPreference = "Stop"
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path (Join-Path $PSScriptRoot "..\include\sounds_ioctl.h"))) {
    $Root = Split-Path $PSScriptRoot -Parent
}
$DriverRoot = Split-Path $PSScriptRoot -Parent
$Work = Join-Path $DriverRoot "build\sysvad"
$Overlay = Join-Path $DriverRoot "sysvad_overlay"
$SamplesRepo = Join-Path $DriverRoot "build\Windows-driver-samples"

Write-Host "SoundsPhone: chuẩn bị nguồn SYSVAD..."

New-Item -ItemType Directory -Force -Path (Join-Path $DriverRoot "build") | Out-Null

if (-not (Test-Path $SamplesRepo)) {
    Write-Host "Đang clone Windows-driver-samples (sparse)..."
    git clone --depth 1 --filter=blob:none --sparse https://github.com/microsoft/Windows-driver-samples.git $SamplesRepo
    Push-Location $SamplesRepo
    git sparse-checkout set audio/sysvad
    Pop-Location
}

if (Test-Path $Work) {
    Remove-Item -Recurse -Force $Work
}
Copy-Item -Recurse (Join-Path $SamplesRepo "audio\sysvad") $Work

# Copy ring buffer + hook
Copy-Item (Join-Path $DriverRoot "include\sounds_ioctl.h") (Join-Path $Work "sounds_ioctl.h") -Force
Copy-Item (Join-Path $DriverRoot "src\ringbuffer.h") (Join-Path $Work "ringbuffer.h") -Force
Copy-Item (Join-Path $DriverRoot "src\ringbuffer.c") (Join-Path $Work "ringbuffer.c") -Force
Copy-Item (Join-Path $Overlay "SoundsSaveHook.h") (Join-Path $Work "SoundsSaveHook.h") -Force
Copy-Item (Join-Path $Overlay "SoundsSaveHook.cpp") (Join-Path $Work "SoundsSaveHook.cpp") -Force

# Patch SaveData.cpp — gọi hook khi ghi PCM
$SaveData = Join-Path $Work "SaveData.cpp"
if (Test-Path $SaveData) {
    $content = Get-Content $SaveData -Raw
    if ($content -notmatch "SoundsHookOnRender") {
        if ($content -notmatch "SoundsSaveHook.h") {
            $content = $content -replace '(#include[^\r\n]+)', "`$1`r`n#include `"SoundsSaveHook.h`""
        }
        # Chèn hook gần các chỗ copy buffer — thêm hàm wrapper cuối file
        $content += @"

// --- Sounds Phone overlay ---
extern "C" void SoundsPhone_OnFrame(const void* buffer, ULONG length, BOOL active)
{
    SoundsHookOnRender(buffer, length, active ? TRUE : FALSE);
}
"@
        Set-Content -Path $SaveData -Value $content -Encoding UTF8
        Write-Host "Đã gắn overlay vào SaveData.cpp (cần gọi SoundsPhone_OnFrame từ WriteBytes/ReadBytes)."
    }
}

# Đổi chuỗi hiển thị SYSVAD → Sounds Phone trong INF nếu có
Get-ChildItem $Work -Filter *.inf -Recurse | ForEach-Object {
    $inf = Get-Content $_.FullName -Raw
    $inf2 = $inf -replace 'SYSVAD \(with APO Extensions\)', 'Sounds Phone' `
                 -replace 'SysVAD', 'Sounds Phone' `
                 -replace 'Microsoft Virtual Audio Device', 'Sounds Phone'
    if ($inf2 -ne $inf) {
        Set-Content $_.FullName $inf2 -Encoding UTF8
        Write-Host "Đã đổi friendly name trong $($_.Name)"
    }
}

Write-Host ""
Write-Host "Xong. Mở solution trong: $Work"
Write-Host "Thêm ringbuffer.c + SoundsSaveHook.cpp vào project, gọi SoundsHookInitRing/CreateControl trong DriverEntry."
Write-Host "Build bằng VS + WDK, rồi: pnputil /add-driver SoundsPhone.inf /install"
