#Requires -Version 5.1
<#
.SYNOPSIS
  Clone Microsoft SYSVAD sample và áp overlay Sounds Phone (tự động ghép hook).
.NOTES
  Cần Git. Build bằng ci-build.ps1 hoặc VS 2022 + WDK.
#>
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_utf8.ps1")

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
Write-Utf8NoBom -Path (Join-Path $Work "ringbuffer.h") -Value $ringH
Copy-Item (Join-Path $DriverRoot "src\ringbuffer.c") (Join-Path $Work "ringbuffer.c") -Force

$hookH = Get-Content (Join-Path $Overlay "SoundsSaveHook.h") -Raw
$hookH = $hookH -replace '(?s)#if defined\(SOUNDS_FLAT_INCLUDES\).*?#endif', "#include `"sounds_ioctl.h`"`r`n#include `"ringbuffer.h`""
Write-Utf8NoBom -Path (Join-Path $Work "SoundsSaveHook.h") -Value $hookH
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
Write-Utf8NoBom -Path $Vcx -Value $vcxContent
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

Write-Utf8NoBom -Path $Adapter -Value $adapterContent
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

# Quan trọng: mặc định g_DoNotCreateDataFiles=1 nên ReadBytes không chạy → ring trống.
# Gọi SoundsHookOnRender ngoài nhánh dump file.
if ($streamContent -notmatch "Sounds Phone: luôn ghi PCM vào ring") {
    $oldBlock = @'
        if (!g_DoNotCreateDataFiles)
        {
            // Read from buffer and write to a file.
            ReadBytes(ByteDisplacement);
        }
'@
    $newBlock = @'
        // Sounds Phone: luôn ghi PCM vào ring (không phụ thuộc dump WAV)
        {
            ULONG soundsOffset = m_ullLinearPosition % m_ulDmaBufferSize;
            ULONG soundsRemain = ByteDisplacement;
            while (soundsRemain > 0)
            {
                ULONG soundsRun = min(soundsRemain, m_ulDmaBufferSize - soundsOffset);
                SoundsHookOnRender(m_pDmaBuffer + soundsOffset, soundsRun, TRUE);
                soundsOffset = (soundsOffset + soundsRun) % m_ulDmaBufferSize;
                soundsRemain -= soundsRun;
            }
        }
        if (!g_DoNotCreateDataFiles)
        {
            // Read from buffer and write to a file.
            ReadBytes(ByteDisplacement);
        }
'@
    if ($streamContent.Contains("if (!g_DoNotCreateDataFiles)")) {
        # Khớp cả CRLF / LF
        $pattern = 'if\s*\(\s*!g_DoNotCreateDataFiles\s*\)\s*\{\s*// Read from buffer and write to a file\.\s*ReadBytes\s*\(\s*ByteDisplacement\s*\)\s*;\s*\}'
        $replaced = [regex]::Replace($streamContent, $pattern, {
            param($m)
            return $newBlock.TrimEnd()
        }, 1)
        if ($replaced -eq $streamContent) {
            # Fallback: chèn trước if (!g_DoNotCreateDataFiles) gần ReadBytes
            $idx = $streamContent.LastIndexOf("ReadBytes(ByteDisplacement)")
            if ($idx -lt 0) { throw "Không tìm thấy ReadBytes(ByteDisplacement) để gắn hook bắt buộc" }
            $ifIdx = $streamContent.LastIndexOf("if (!g_DoNotCreateDataFiles)", $idx)
            if ($ifIdx -lt 0) { throw "Không tìm thấy if (!g_DoNotCreateDataFiles) trước ReadBytes" }
            $streamContent = $streamContent.Insert($ifIdx, @"
        // Sounds Phone: luôn ghi PCM vào ring (không phụ thuộc dump WAV)
        {
            ULONG soundsOffset = m_ullLinearPosition % m_ulDmaBufferSize;
            ULONG soundsRemain = ByteDisplacement;
            while (soundsRemain > 0)
            {
                ULONG soundsRun = min(soundsRemain, m_ulDmaBufferSize - soundsOffset);
                SoundsHookOnRender(m_pDmaBuffer + soundsOffset, soundsRun, TRUE);
                soundsOffset = (soundsOffset + soundsRun) % m_ulDmaBufferSize;
                soundsRemain -= soundsRun;
            }
        }

"@)
        } else {
            $streamContent = $replaced
        }
    }
}
Write-Utf8NoBom -Path $Stream -Value $streamContent
Write-Host "Đã gắn ReadBytes/WriteBytes hook (+ luôn ghi ring)"

# EndpointsCommon đã có AdditionalIncludeDirectories=.. ; chỉ thêm macro flat
$EcVcx = Join-Path $Work "EndpointsCommon\EndpointsCommon.vcxproj"
$ecContent = Get-Content $EcVcx -Raw
if ($ecContent -notmatch "SOUNDS_FLAT_INCLUDES") {
    $ecContent = $ecContent -replace `
        '(<PreprocessorDefinitions>)%\(PreprocessorDefinitions\);', `
        '$1%(PreprocessorDefinitions);SOUNDS_FLAT_INCLUDES;'
    Write-Utf8NoBom -Path $EcVcx -Value $ecContent
    Write-Host "Đã thêm SOUNDS_FLAT_INCLUDES vào EndpointsCommon.vcxproj"
}

# --- Chỉ Speakers + MicIn (bỏ Headphones/HDMI/SPDIF/MicArray/BTH/USB) ---
$MiniPairs = Join-Path $Work "TabletAudioSample\minipairs.h"
if (Test-Path $MiniPairs) {
    $mp = Get-Content $MiniPairs -Raw
    if ($mp -notmatch "Sounds Phone: chi Speakers") {
        $mp = [regex]::Replace($mp,
            '(?s)PENDPOINT_MINIPAIR\s+g_RenderEndpoints\[\]\s*=\s*\{.*?\};',
            @"
PENDPOINT_MINIPAIR  g_RenderEndpoints[] =
{
    // Sounds Phone: chi Speakers
    &SpeakerMiniports,
};
"@)
        $mp = [regex]::Replace($mp,
            '(?s)PENDPOINT_MINIPAIR\s+g_CaptureEndpoints\[\]\s*=\s*\{.*?\};',
            @"
PENDPOINT_MINIPAIR  g_CaptureEndpoints[] =
{
    // Sounds Phone: chi 1 mic
    &MicInMiniports,
};
"@)
        Write-Utf8NoBom -Path $MiniPairs -Value $mp
        Write-Host "Đã thu gọn minipairs.h (Speakers + MicIn)"
    }
}

# Giữ SYSVAD_BTH_BYPASS / SYSVAD_USB_SIDEBAND trong vcxproj (tránh lỗi link ifdef).
# Endpoint BTH/USB không vào g_*Endpoints nên không hiện trong Sound.

# --- Audio Engine Speakers: default 48 kHz (tránh DMA 44.1 → Host/Android 48k bị rè) ---
$SpeakerWav = Join-Path $Work "EndpointsCommon\speakerwavtable.h"
if (Test-Path $SpeakerWav) {
    $sw = Get-Content $SpeakerWav -Raw
    if ($sw -notmatch 'Sounds Phone: engine default 48k') {
        $sw2 = [regex]::Replace(
            $sw,
            '(SpeakerAudioEngineSupportedDeviceFormats\[\]\s*=\s*\{\s*\{\s*// 0 : First entry[^\]]*WAVE_FORMAT_EXTENSIBLE,\s*\r?\n\s*2,\s*\r?\n\s*)44100,\s*\r?\n\s*176400,',
            '${1}48000, /* Sounds Phone: engine default 48k */' + "`r`n                192000,",
            1)
        if ($sw2 -eq $sw) {
            # Fallback: chỉ đổi cặp rate/avgBytes đầu tiên trong file
            $sw2 = [regex]::Replace($sw, '(?m)^(\s*)44100,\s*\r?\n(\s*)176400,', '${1}48000, /* Sounds Phone: engine default 48k */' + "`r`n`${2}192000,", 1)
        }
        if ($sw2 -ne $sw) {
            Write-Utf8NoBom -Path $SpeakerWav -Value $sw2
            Write-Host "Đã đặt Speakers Audio Engine default = 48000"
        } else {
            Write-Host "Cảnh báo: không đổi được default 48k trong speakerwavtable.h"
        }
    }
}

# --- Branding INF/INX + chỉ Speakers/MicIn interfaces ---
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
        -replace 'SYSVAD Wave Microphone Headphone', 'Sounds Phone Mic' `
        -replace 'SYSVAD Topology Microphone Headphone', 'Sounds Phone Mic Topology' `
        -replace 'Root\\sysvad_ComponentizedAudioSample', 'ROOT\SoundsPhone' `
        -replace 'Root\\Sysvad_ComponentizedAudioSample', 'ROOT\SoundsPhone'

    # Cắt [SYSVAD_SA.NT.Interfaces] còn Speakers + MicIn
    if ($inf2 -match '\[SYSVAD_SA\.NT\.Interfaces\]') {
        $slimInterfaces = @"
[SYSVAD_SA.NT.Interfaces]
;
; Sounds Phone: Speakers + MicIn only
;
AddInterface=%KSCATEGORY_AUDIO%, %KSNAME_WaveSpeaker%, SYSVAD.I.WaveSpeaker
AddInterface=%KSCATEGORY_RENDER%, %KSNAME_WaveSpeaker%, SYSVAD.I.WaveSpeaker
AddInterface=%KSCATEGORY_REALTIME%, %KSNAME_WaveSpeaker%, SYSVAD.I.WaveSpeaker
AddInterface=%KSCATEGORY_AUDIO%, %KSNAME_TopologySpeaker%, SYSVAD.I.TopologySpeaker
AddInterface=%KSCATEGORY_TOPOLOGY%, %KSNAME_TopologySpeaker%, SYSVAD.I.TopologySpeaker

AddInterface=%KSCATEGORY_AUDIO%,    %KSNAME_WaveMicIn%, SYSVAD.I.WaveMicIn
AddInterface=%KSCATEGORY_REALTIME%, %KSNAME_WaveMicIn%, SYSVAD.I.WaveMicIn
AddInterface=%KSCATEGORY_CAPTURE%,  %KSNAME_WaveMicIn%, SYSVAD.I.WaveMicIn
AddInterface=%KSCATEGORY_AUDIO%,    %KSNAME_TopologyMicIn%, SYSVAD.I.TopologyMicIn
AddInterface=%KSCATEGORY_TOPOLOGY%, %KSNAME_TopologyMicIn%, SYSVAD.I.TopologyMicIn

"@
        $inf2 = [regex]::Replace($inf2,
            '(?s)\[SYSVAD_SA\.NT\.Interfaces\].*?(?=\[SYSVAD_SA\.NT\.Services\])',
            $slimInterfaces)
    }

    if ($inf2 -ne $inf) {
        Write-Utf8NoBom -Path $_.FullName -Value $inf2
        Write-Host "Đã brand/thu gọn $($_.Name)"
    }
}

Write-Host ""
Write-Host "Xong. Nguồn tại: $Work"
Write-Host "Chạy ci-build.ps1 để MSBuild, hoặc mở sysvad.sln trong VS + WDK."
