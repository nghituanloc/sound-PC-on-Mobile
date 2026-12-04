#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Bật test-signing (nếu chưa) và cài driver Sounds Phone từ thư mục artifact.
.NOTES
  Chạy trong thư mục có SoundsPhone.sys + ComponentizedAudioSample.inf (hoặc cạnh script sau khi copy).
#>
$ErrorActionPreference = "Stop"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    throw "Cần chạy PowerShell với quyền Administrator."
}

$Here = $PSScriptRoot
if (-not $Here) { $Here = Get-Location }

$Inf = Join-Path $Here "ComponentizedAudioSample.inf"
$Sys = Join-Path $Here "SoundsPhone.sys"
$HwId = "ROOT\SoundsPhone"

if (-not (Test-Path $Sys)) {
    throw "Thiếu SoundsPhone.sys trong $Here"
}
if (-not (Test-Path $Inf)) {
    # Fallback INF stub trong repo (không đủ topology SYSVAD)
    $stub = Join-Path $Here "SoundsPhone.inf"
    if (Test-Path $stub) {
        $Inf = $stub
        Write-Host "Cảnh báo: dùng SoundsPhone.inf stub. Nên dùng ComponentizedAudioSample.inf từ CI."
    } else {
        throw "Thiếu ComponentizedAudioSample.inf trong $Here"
    }
}

# Test-signing
$ts = bcdedit /enum "{current}" | Select-String -Pattern "testsigning\s+Yes"
if (-not $ts) {
    Write-Host "Đang bật testsigning..."
    bcdedit /set testsigning on | Out-Host
    Write-Host ""
    Write-Host "Đã bật test-signing. Hãy KHỞI ĐỘNG LẠI máy, rồi chạy lại script này."
    exit 2
}
Write-Host "testsigning: đang bật"

function Prepare-InfForInstall {
    param([string]$InfPath, [string]$PackageDir)
    $inf = Get-Content $InfPath -Raw
    $changed = $false

    # Bỏ CatalogFile nếu không có .cat (test-signing)
    if ($inf -match '(?m)^CatalogFile\s*=\s*(.+)$') {
        $catName = $Matches[1].Trim()
        if (-not (Test-Path (Join-Path $PackageDir $catName))) {
            $inf = $inf -replace '(?m)^CatalogFile\s*=\s*.+\r?\n', ''
            $changed = $true
            Write-Host "Đã bỏ CatalogFile ($catName không có trong gói)."
        }
    }

    # Bỏ mọi file trong SourceDisksFiles nếu thiếu trên đĩa
    $missing = @()
    foreach ($m in [regex]::Matches($inf, '(?m)^([A-Za-z0-9_\-\.]+)=222\s*$')) {
        $fname = $m.Groups[1].Value
        if (-not (Test-Path (Join-Path $PackageDir $fname))) {
            $missing += $fname
        }
    }
    foreach ($fname in $missing) {
        Write-Host "Thiếu $fname — gỡ khỏi INF."
        $esc = [regex]::Escape($fname)
        $inf = $inf -replace "(?im)^$esc=222\s*\r?\n", ''
        $inf = $inf -replace "(?im)^$esc=SignatureAttributes\.\w+\s*\r?\n", ''
        $inf = $inf -replace "(?im)^$esc\s*\r?\n", ''
        $changed = $true
    }

    if ($missing.Count -gt 0) {
        $inf = $inf -replace 'CopyFiles=SYSVAD_SA\.CopyList,KEYWORDDETECTORCONTOSOADAPTER\.CopyList', 'CopyFiles=SYSVAD_SA.CopyList'
        $inf = $inf -replace 'AddReg=SYSVAD_SA\.AddReg,KEYWORDDETECTORCONTOSOADAPTER\.AddReg', 'AddReg=SYSVAD_SA.AddReg'
        $changed = $true
    }

    if ($changed) {
        $bak = "$InfPath.orig"
        if (-not (Test-Path $bak)) {
            Copy-Item $InfPath $bak -Force
        }
        $utf8 = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($InfPath, $inf, $utf8)
        Write-Host "Đã chuẩn hóa INF để cài test-signing."
    }
}

Prepare-InfForInstall -InfPath $Inf -PackageDir $Here

function Find-Devcon {
    $candidates = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\Tools\*\x64\devcon.exe",
        "${env:ProgramFiles(x86)}\Windows Kits\10\Tools\x64\devcon.exe",
        "$Here\devcon.exe"
    )
    foreach ($pat in $candidates) {
        $hit = Get-Item $pat -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Install-RootDeviceSetupApi {
    param([string]$InfPath, [string]$HardwareId)

    $code = @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class SoundsSetupApi {
    public const int DIGCF_PRESENT = 0x00000002;
    public const int DIF_REGISTERDEVICE = 0x00000019;
    public const int DIF_REGISTERINSTALLER = 0x0000001A;
    public const int MAX_CLASS_NAME_LEN = 32;

    [StructLayout(LayoutKind.Sequential)]
    public struct SP_DEVINFO_DATA {
        public int cbSize;
        public Guid ClassGuid;
        public int DevInst;
        public IntPtr Reserved;
    }

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr SetupDiCreateDeviceInfoListEx(IntPtr ClassGuid, IntPtr hwndParent, IntPtr MachineName, IntPtr Reserved);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetupDiDestroyDeviceInfoList(IntPtr DeviceInfoSet);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetupDiGetINFClass(string InfName, out Guid ClassGuid, StringBuilder ClassName, int ClassNameSize, IntPtr RequiredSize);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetupDiCreateDeviceInfo(IntPtr DeviceInfoSet, string DeviceName, ref Guid ClassGuid, string DeviceDescription, IntPtr hwndParent, int CreationFlags, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, int Property, byte[] PropertyBuffer, int PropertyBufferSize);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetupDiCallClassInstaller(int InstallFunction, IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("newdev.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr hwndParent, string HardwareId, string FullInfPath, uint InstallFlags, out bool bRebootRequired);

    public const int SPDRP_HARDWAREID = 1;
    public const int DICD_GENERATE_ID = 0x00000001;
    public const uint INSTALLFLAG_FORCE = 0x00000001;

    public static string CreateAndInstall(string infPath, string hwid) {
        Guid classGuid;
        var className = new StringBuilder(MAX_CLASS_NAME_LEN);
        if (!SetupDiGetINFClass(infPath, out classGuid, className, className.Capacity, IntPtr.Zero)) {
            return "SetupDiGetINFClass failed: " + Marshal.GetLastWin32Error();
        }
        IntPtr devInfo = SetupDiCreateDeviceInfoList(ref classGuid, IntPtr.Zero);
        if (devInfo == IntPtr.Zero || devInfo == new IntPtr(-1)) {
            return "SetupDiCreateDeviceInfoList failed: " + Marshal.GetLastWin32Error();
        }
        try {
            var data = new SP_DEVINFO_DATA();
            data.cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            if (!SetupDiCreateDeviceInfo(devInfo, className.ToString(), ref classGuid, null, IntPtr.Zero, DICD_GENERATE_ID, ref data)) {
                return "SetupDiCreateDeviceInfo failed: " + Marshal.GetLastWin32Error();
            }
            byte[] hwidBuf = Encoding.Unicode.GetBytes(hwid + "\0\0");
            if (!SetupDiSetDeviceRegistryProperty(devInfo, ref data, SPDRP_HARDWAREID, hwidBuf, hwidBuf.Length)) {
                return "SetupDiSetDeviceRegistryProperty failed: " + Marshal.GetLastWin32Error();
            }
            if (!SetupDiCallClassInstaller(DIF_REGISTERDEVICE, devInfo, ref data)) {
                return "SetupDiCallClassInstaller failed: " + Marshal.GetLastWin32Error();
            }
            bool reboot;
            if (!UpdateDriverForPlugAndPlayDevices(IntPtr.Zero, hwid, infPath, INSTALLFLAG_FORCE, out reboot)) {
                int err = Marshal.GetLastWin32Error();
                if (err != 0) {
                    return "UpdateDriverForPlugAndPlayDevices failed: " + err;
                }
            }
            return reboot ? "OK_REBOOT" : "OK";
        } finally {
            SetupDiDestroyDeviceInfoList(devInfo);
        }
    }
}
"@

    if (-not ([System.Management.Automation.PSTypeName]'SoundsSetupApi').Type) {
        Add-Type -TypeDefinition $code -Language CSharp
    }
    $result = [SoundsSetupApi]::CreateAndInstall((Resolve-Path $InfPath).Path, $HardwareId)
    return $result
}

Write-Host "Đang thêm driver vào Driver Store..."
pnputil /add-driver $Inf /install | Out-Host

$devcon = Find-Devcon
if ($devcon) {
    Write-Host "Dùng devcon: $devcon"
    & $devcon install $Inf $HwId
    if ($LASTEXITCODE -ne 0) {
        Write-Host "devcon trả mã $LASTEXITCODE — thử SetupAPI..."
        $r = Install-RootDeviceSetupApi -InfPath $Inf -HardwareId $HwId
        Write-Host "SetupAPI: $r"
    }
} else {
    Write-Host "Không thấy devcon — tạo thiết bị ROOT bằng SetupAPI..."
    $r = Install-RootDeviceSetupApi -InfPath $Inf -HardwareId $HwId
    Write-Host "SetupAPI: $r"
    if ($r -notmatch '^OK') {
        Write-Host ""
        Write-Host "Cài thủ công: Device Manager → Action → Add legacy hardware → $Inf"
        Write-Host "Hardware ID: $HwId"
        exit 1
    }
}

Write-Host ""
Write-Host "Xong. Kiểm tra: Settings → System → Sound → Output/Input tìm Sounds Phone."
Write-Host "Có thể cần rút/cắm tai nghe hoặc mở Sound settings để endpoint hiện đủ."
