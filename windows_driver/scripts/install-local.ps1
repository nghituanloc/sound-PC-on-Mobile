#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Test-sign + cài driver Sounds Phone từ thư mục artifact.
.NOTES
  Cần: SoundsPhone.sys + ComponentizedAudioSample.inf
  Dùng Windows SDK (signtool/makecat) để tạo .cat và ký thử.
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
if (-not $Here) { $Here = (Get-Location).Path }

$Inf = Join-Path $Here "ComponentizedAudioSample.inf"
$Sys = Join-Path $Here "SoundsPhone.sys"
$Cat = Join-Path $Here "SoundsPhone.cat"
$HwId = "ROOT\SoundsPhone"
$CertSubject = "CN=SoundsPhone Test"

if (-not (Test-Path $Sys)) {
    throw "Thiếu SoundsPhone.sys trong $Here"
}
if (-not (Test-Path $Inf)) {
    $stub = Join-Path $Here "SoundsPhone.inf"
    if (Test-Path $stub) {
        $Inf = $stub
        Write-Host "Cảnh báo: dùng SoundsPhone.inf stub."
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

function Find-KitTool {
    param([string]$Name)
    $roots = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin",
        "${env:ProgramFiles(x86)}\Windows Kits\10\App Certification Kit"
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $hit = Get-ChildItem $root -Recurse -Filter $Name -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\' -or $_.Directory.Name -eq 'App Certification Kit' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
        $hit = Get-ChildItem $root -Recurse -Filter $Name -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Write-Utf8NoBom([string]$Path, [string]$Value) {
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Path, $Value, $utf8)
}

function Prepare-InfForInstall {
    param([string]$InfPath, [string]$PackageDir, [string]$CatalogName)

    $inf = Get-Content $InfPath -Raw
    $bak = "$InfPath.orig"
    if (-not (Test-Path $bak)) {
        Copy-Item $InfPath $bak -Force
    }

    # Bỏ DRM / PETrust attributes (test package)
    $inf = $inf -replace '(?ms)^\[SignatureAttributes\][^\[]*', ''
    $inf = $inf -replace '(?ms)^\[SignatureAttributes\.[^\]]+\][^\[]*', ''

    # Bỏ file SourceDisksFiles thiếu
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
        $inf = $inf -replace "(?im)^$esc\s*\r?\n", ''
    }
    if ($missing.Count -gt 0) {
        $inf = $inf -replace 'CopyFiles=SYSVAD_SA\.CopyList,KEYWORDDETECTORCONTOSOADAPTER\.CopyList', 'CopyFiles=SYSVAD_SA.CopyList'
        $inf = $inf -replace 'AddReg=SYSVAD_SA\.AddReg,KEYWORDDETECTORCONTOSOADAPTER\.AddReg', 'AddReg=SYSVAD_SA.AddReg'
    }

    # Gắn CatalogFile
    if ($inf -match '(?m)^CatalogFile\s*=') {
        $inf = $inf -replace '(?m)^CatalogFile\s*=\s*.+$', "CatalogFile = $CatalogName"
    } else {
        $inf = $inf -replace '(?m)^(\[Version\]\s*\r?\n)', "`$1CatalogFile = $CatalogName`r`n"
    }

    Write-Utf8NoBom -Path $InfPath -Value $inf
    Write-Host "Đã chuẩn hóa INF + CatalogFile=$CatalogName"
}

function Ensure-TestCertificate {
    param([string]$Subject)

    $existing = Get-ChildItem Cert:\LocalMachine\My -CodeSigningCert -ErrorAction SilentlyContinue |
        Where-Object { $_.Subject -eq $Subject -and $_.NotAfter -gt (Get-Date) } |
        Select-Object -First 1
    if ($existing) {
        Write-Host "Dùng chứng chỉ có sẵn: $($existing.Thumbprint)"
        return $existing
    }

    Write-Host "Tạo chứng chỉ code-signing thử: $Subject"
    $cert = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject $Subject `
        -CertStoreLocation Cert:\LocalMachine\My `
        -KeyExportPolicy Exportable `
        -KeySpec Signature `
        -KeyLength 2048 `
        -HashAlgorithm SHA256 `
        -NotAfter (Get-Date).AddYears(5)

    $tmpCer = Join-Path $env:TEMP "SoundsPhoneTest.cer"
    Export-Certificate -Cert $cert -FilePath $tmpCer -Force | Out-Null
    Import-Certificate -FilePath $tmpCer -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    Import-Certificate -FilePath $tmpCer -CertStoreLocation Cert:\LocalMachine\TrustedPublisher | Out-Null
    Remove-Item $tmpCer -Force -ErrorAction SilentlyContinue
    Write-Host "Đã import chứng chỉ vào Root + TrustedPublisher: $($cert.Thumbprint)"
    return $cert
}

function New-DriverCatalog {
    param(
        [string]$PackageDir,
        [string]$CatPath,
        [string]$MakeCat,
        [string[]]$Files
    )

    $cdf = Join-Path $PackageDir "SoundsPhone.cdf"
    $catName = [IO.Path]::GetFileName($CatPath)
    $lines = @(
        "[CatalogHeader]",
        "Name=$catName",
        "ResultDir=.",
        "PublicVersion=0x0000001",
        "EncodingType=0x00010001",
        "CATATTR1=0x10010001:OSAttr:2:10.0",
        "",
        "[CatalogFiles]"
    )
    $i = 1
    foreach ($f in $Files) {
        $leaf = [IO.Path]::GetFileName($f)
        $lines += "<hash>File$i=$leaf"
        $i++
    }
    Write-Utf8NoBom -Path $cdf -Value ($lines -join "`r`n")

    Push-Location $PackageDir
    try {
        if (Test-Path $CatPath) { Remove-Item $CatPath -Force }
        & $MakeCat -v $cdf
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $CatPath)) {
            throw "MakeCat thất bại (exit=$LASTEXITCODE). Cần Windows SDK (makecat.exe)."
        }
        Write-Host "Đã tạo catalog: $CatPath"
    } finally {
        Pop-Location
    }
}

function Sign-File {
    param([string]$SignTool, [string]$Thumbprint, [string]$FilePath)
    Write-Host "Ký: $([IO.Path]::GetFileName($FilePath))"
    & $SignTool sign /fd SHA256 /sm /s My /sha1 $Thumbprint /v $FilePath
    if ($LASTEXITCODE -ne 0) {
        throw "SignTool thất bại trên $FilePath (exit=$LASTEXITCODE)"
    }
}

# --- Chuẩn bị INF + ký ---
Prepare-InfForInstall -InfPath $Inf -PackageDir $Here -CatalogName "SoundsPhone.cat"

$signTool = Find-KitTool "signtool.exe"
$makeCat = Find-KitTool "makecat.exe"
if (-not $signTool) { throw "Không tìm thấy signtool.exe. Cài Windows SDK/WDK." }
if (-not $makeCat) { throw "Không tìm thấy makecat.exe. Cài Windows SDK/WDK." }
Write-Host "SignTool: $signTool"
Write-Host "MakeCat: $makeCat"

$cert = Ensure-TestCertificate -Subject $CertSubject

$catalogFiles = @($Sys, $Inf)
$ico = Join-Path $Here "SoundsPhone.ico"
# Chỉ thêm ico nếu INF còn liệt kê
$infText = Get-Content $Inf -Raw
if ((Test-Path $ico) -and $infText -match 'SoundsPhone\.ico') {
    $catalogFiles += $ico
}

Sign-File -SignTool $signTool -Thumbprint $cert.Thumbprint -FilePath $Sys
New-DriverCatalog -PackageDir $Here -CatPath $Cat -MakeCat $makeCat -Files $catalogFiles
Sign-File -SignTool $signTool -Thumbprint $cert.Thumbprint -FilePath $Cat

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
    public const int DIF_REGISTERDEVICE = 0x00000019;
    public const int MAX_CLASS_NAME_LEN = 32;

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
                    return "UpdateDriverForPlugAndPlayDevices failed: 0x" + err.ToString("X8");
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
    return [SoundsSetupApi]::CreateAndInstall((Resolve-Path $InfPath).Path, $HardwareId)
}

# Gỡ bản cũ (nhiều endpoint / ROOT\MEDIA trùng) trước khi cài
Write-Host "Dọn thiết bị Sounds Phone cũ..."
Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.InstanceId -like 'ROOT\MEDIA\*' -or $_.InstanceId -like 'ROOT\SoundsPhone*' -or
    ($_.FriendlyName -eq 'Sounds Phone' -and $_.Class -eq 'MEDIA')
} | ForEach-Object {
    Write-Host "  Remove $($_.InstanceId)"
    try { Disable-PnpDevice -InstanceId $_.InstanceId -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    pnputil /remove-device "$($_.InstanceId)" 2>&1 | Out-Null
}

Write-Host "Đang thêm driver vào Driver Store..."
pnputil /add-driver $Inf /install | Out-Host
$pnpExit = $LASTEXITCODE
if ($pnpExit -ne 0) {
    Write-Host "pnputil exit=$pnpExit — vẫn thử tạo thiết bị ROOT..."
}

$devcon = Find-Devcon
$ok = $false
if ($devcon) {
    Write-Host "Dùng devcon: $devcon"
    & $devcon install $Inf $HwId
    if ($LASTEXITCODE -eq 0) { $ok = $true }
}

if (-not $ok) {
    Write-Host "Tạo thiết bị ROOT bằng SetupAPI..."
    $r = Install-RootDeviceSetupApi -InfPath $Inf -HardwareId $HwId
    Write-Host "SetupAPI: $r"
    if ($r -match '^OK') { $ok = $true }
}

if (-not $ok) {
    Write-Host ""
    if ($r -match '0x00000430' -or $r -match '0x430') {
        Write-Host "Loi 0x430: service cu dang danh dau xoa (sau khi go driver)."
        Write-Host "Can KHOI DONG LAI may, roi chay lai:"
        Write-Host "  powershell -ExecutionPolicy Bypass -File .\install-local.ps1"
        exit 2
    }
    Write-Host "Tu dong chua xong. Cai thu cong:"
    Write-Host "Device Manager → Action → Add legacy hardware → $Inf"
    Write-Host "Hardware ID: $HwId"
    exit 1
}

# Bật ghi PCM (bản CI cũ từng chặn bằng DoNotCreateDataFiles=1)
$paramPath = "HKLM:\SYSTEM\CurrentControlSet\Services\sysvad_componentizedaudiosample\Parameters"
if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\sysvad_componentizedaudiosample") {
    New-Item -Path $paramPath -Force | Out-Null
    New-ItemProperty -Path $paramPath -Name "DoNotCreateDataFiles" -PropertyType DWord -Value 0 -Force | Out-Null
    Write-Host "DoNotCreateDataFiles=0"
}

Write-Host ""
Write-Host "Xong. Settings → System → Sound → chỉ Speakers (Sounds Phone) và mic."
Write-Host "Chọn Speakers (Sounds Phone) làm Default, phát nhạc, mở Sounds Host."
