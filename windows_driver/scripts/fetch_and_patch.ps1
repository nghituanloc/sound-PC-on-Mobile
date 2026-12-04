#Requires -Version 5.1
<#
.SYNOPSIS
  Clone Microsoft SYSVAD sample và áp overlay Sounds Phone (tự động ghép hook).
.NOTES
  Cần Git. Build bằng ci-build.ps1 hoặc VS 2022 + WDK.
#>
$ErrorActionPreference = "Stop"
$DriverRoot = Split-Path $PSScriptRoot -Parent
$Work = Join-Path $DriverRoot "build\sysvad"
$Overlay = Join-Path $DriverRoot "sysvad_overlay"
$SamplesRepo = Join-Path $DriverRoot "build\Windows-driver-samples"

function Insert-AfterFirstMatch {
    param(
        [string]$Content,
        [string]$Pattern,
        [string]$Insert,
        [string]$AlreadyMarker
    )
    if ($Content -match [regex]::Escape($AlreadyMarker)) {
        return $Content
    }
    $m = [regex]::Match($Content, $Pattern, [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $m.Success) {
        throw "Không tìm thấy mẫu patch: $Pattern"
    }
    return $Content.Insert($m.Index + $m.Length, $Insert)
}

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

# Copy ring + hook (flat includes trong work tree)
Copy-Item (Join-Path $DriverRoot "include\sounds_ioctl.h") (Join-Path $Work "sounds_ioctl.h") -Force
$ringH = Get-Content (Join-Path $DriverRoot "src\ringbuffer.h") -Raw
$ringH = $ringH -replace '#include\s+"\.\./include/sounds_ioctl\.h"', '#include "sounds_ioctl.h"'
Set-Content -Path (Join-Path $Work "ringbuffer.h") -Value $ringH -Encoding UTF8
Copy-Item (Join-Path $DriverRoot "src\ringbuffer.c") (Join-Path $Work "ringbuffer.c") -Force

$hookH = Get-Content (Join-Path $Overlay "SoundsSaveHook.h") -Raw
$hookH = $hookH -replace '(?s)#if defined\(SOUNDS_FLAT_INCLUDES\).*?#endif', "#include `"sounds_ioctl.h`"`r`n#include `"ringbuffer.h`""
Set-Content -Path (Join-Path $Work "SoundsSaveHook.h") -Value $hookH -Encoding UTF8
Copy-Item (Join-Path $Overlay "SoundsSaveHook.cpp") (Join-Path $Work "SoundsSaveHook.cpp") -Force

# --- Patch TabletAudioSample.vcxproj: thêm source + TargetName SoundsPhone ---
$Vcx = Join-Path $Work "TabletAudioSample\TabletAudioSample.vcxproj"
$vcxContent = Get-Content $Vcx -Raw
if ($vcxContent -notmatch "SoundsSaveHook\.cpp") {
    $vcxContent = $vcxContent -replace '(<ClCompile Include="\.\.\\savedata\.cpp"\s*/>)',
        "`$1`r`n    <ClCompile Include=`"..\ringbuffer.c`" />`r`n    <ClCompile Include=`"..\SoundsSaveHook.cpp`" />"
}
$vcxContent = $vcxContent -replace '<TargetName>TabletAudioSample</TargetName>', '<TargetName>SoundsPhone</TargetName>'
# Thêm SOUNDS_FLAT_INCLUDES + include parent
$vcxContent = $vcxContent -replace '(<PreprocessorDefinitions>%\(PreprocessorDefinitions\);_USE_WAVERT_)',
    '<PreprocessorDefinitions>%(PreprocessorDefinitions);SOUNDS_FLAT_INCLUDES;_USE_WAVERT_'
Set-Content -Path $Vcx -Value $vcxContent -Encoding UTF8
Write-Host "Đã cập nhật TabletAudioSample.vcxproj"

# --- Patch adapter.cpp: DriverEntry + DriverUnload ---
$Adapter = Join-Path $Work "adapter.cpp"
$adapterContent = Get-Content $Adapter -Raw
if ($adapterContent -notmatch "SoundsSaveHook\.h") {
    $m = [regex]::Match($adapterContent, '#include\s+[<"]sysvad\.h[>"]\s*\r?\n')
    if (-not $m.Success) {
        $m = [regex]::Match($adapterContent, '#include\s+"simple\.h"\s*\r?\n')
    }
    if ($m.Success) {
        $adapterContent = $adapterContent.Insert($m.Index + $m.Length, "#include `"SoundsSaveHook.h`"`r`n")
    } else {
        throw "Không chèn được #include SoundsSaveHook.h vào adapter.cpp"
    }
}

$adapterContent = Insert-AfterFirstMatch `
    -Content $adapterContent `
    -Pattern 'gPCDriverUnloadRoutine\s*=\s*DriverObject->DriverUnload;\s*DriverObject->DriverUnload\s*=\s*DriverUnload;' `
    -Insert @"

    // Sounds Phone: ring + \\.\SoundsPhone
    {
        NTSTATUS soundsStatus = SoundsHookInitRing();
        if (!NT_SUCCESS(soundsStatus))
        {
            DPF(D_ERROR, ("SoundsHookInitRing failed, 0x%x", soundsStatus));
            ntStatus = soundsStatus;
            goto Done;
        }
        soundsStatus = SoundsHookCreateControl(DriverObject);
        if (!NT_SUCCESS(soundsStatus))
        {
            DPF(D_ERROR, ("SoundsHookCreateControl failed, 0x%x", soundsStatus));
            SoundsHookDestroyRing();
            ntStatus = soundsStatus;
            goto Done;
        }
    }
"@ `
    -AlreadyMarker "SoundsHookInitRing"

$adapterContent = Insert-AfterFirstMatch `
    -Content $adapterContent `
    -Pattern 'DPF\(D_TERSE,\s*\("\[DriverUnload\]"\)\);' `
    -Insert @"

    SoundsHookDeleteControl();
    SoundsHookDestroyRing();
"@ `
    -AlreadyMarker "SoundsHookDeleteControl"

Set-Content -Path $Adapter -Value $adapterContent -Encoding UTF8
Write-Host "Đã gắn DriverEntry/Unload hook"

# --- Patch minwavertstream.cpp: render + mic ---
$Stream = Join-Path $Work "EndpointsCommon\minwavertstream.cpp"
$streamContent = Get-Content $Stream -Raw
if ($streamContent -notmatch "SoundsSaveHook\.h") {
    $m = [regex]::Match($streamContent, '#include\s+"[^"]+"\s*\r?\n')
    if ($m.Success) {
        $streamContent = $streamContent.Insert($m.Index + $m.Length, "#include `"SoundsSaveHook.h`"`r`n")
    } else {
        $streamContent = "#include `"SoundsSaveHook.h`"`r`n" + $streamContent
    }
}

if ($streamContent -notmatch "SoundsHookOnRender") {
    $streamContent = $streamContent -replace `
        '(m_SaveData\.WriteData\(m_pDmaBuffer\s*\+\s*bufferOffset,\s*runWrite\);)', `
        "SoundsHookOnRender(m_pDmaBuffer + bufferOffset, runWrite, TRUE);`r`n        `$1"
}

if ($streamContent -notmatch "SoundsHookOnMicRead") {
    $streamContent = $streamContent -replace `
        '(m_ToneGenerator\.GenerateSine\(m_pDmaBuffer\s*\+\s*bufferOffset,\s*runWrite\);)', `
        "SoundsHookOnMicRead(m_pDmaBuffer + bufferOffset, runWrite);"
}
Set-Content -Path $Stream -Value $streamContent -Encoding UTF8
Write-Host "Đã gắn ReadBytes/WriteBytes hook"

# EndpointsCommon đã có AdditionalIncludeDirectories=.. ; chỉ thêm macro flat
$EcVcx = Join-Path $Work "EndpointsCommon\EndpointsCommon.vcxproj"
$ecContent = Get-Content $EcVcx -Raw
if ($ecContent -notmatch "SOUNDS_FLAT_INCLUDES") {
    $ecContent = $ecContent -replace `
        '(<PreprocessorDefinitions>)%\(PreprocessorDefinitions\);', `
        '$1%(PreprocessorDefinitions);SOUNDS_FLAT_INCLUDES;'
    Set-Content -Path $EcVcx -Value $ecContent -Encoding UTF8
    Write-Host "Đã thêm SOUNDS_FLAT_INCLUDES vào EndpointsCommon.vcxproj"
}

# --- Branding INF/INX ---
Get-ChildItem $Work -Filter *.inx -Recurse | ForEach-Object {
    $inf = Get-Content $_.FullName -Raw
    $inf2 = $inf `
        -replace 'tabletaudiosample\.sys', 'SoundsPhone.sys' `
        -replace 'TODO-Set-Provider', 'Sounds' `
        -replace 'TODO-Set-Manufacturer', 'Sounds' `
        -replace 'TODO-Set-Copyright', 'Sounds' `
        -replace 'Virtual Audio Device \(WDM\) - Tablet Sample Driver', 'Sounds Phone Virtual Audio Driver' `
        -replace 'Virtual Audio Device \(WDM\) - Tablet Sample', 'Sounds Phone' `
        -replace 'SYSVAD Wave Speaker', 'Sounds Phone' `
        -replace 'SYSVAD Topology Speaker', 'Sounds Phone Topology' `
        -replace 'SYSVAD Wave Speaker Headphone', 'Sounds Phone Headphone' `
        -replace 'SYSVAD Topology Speaker Headphone', 'Sounds Phone Headphone Topology' `
        -replace 'SYSVAD Wave Microphone Headphone', 'Sounds Phone Mic' `
        -replace 'SYSVAD Topology Microphone Headphone', 'Sounds Phone Mic Topology' `
        -replace 'SYSVAD Wave Microphone Array - Front', 'Sounds Phone Mic Array' `
        -replace 'SYSVAD Topology Microphone Array - Front', 'Sounds Phone Mic Array Topology' `
        -replace 'Root\\sysvad_ComponentizedAudioSample', 'ROOT\SoundsPhone' `
        -replace 'Root\\Sysvad_ComponentizedAudioSample', 'ROOT\SoundsPhone'
    if ($inf2 -ne $inf) {
        Set-Content $_.FullName $inf2 -Encoding UTF8
        Write-Host "Đã brand $($_.Name)"
    }
}

Write-Host ""
Write-Host "Xong. Nguồn tại: $Work"
Write-Host "Chạy ci-build.ps1 để MSBuild, hoặc mở sysvad.sln trong VS + WDK."
