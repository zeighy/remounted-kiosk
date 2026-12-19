# Writes an Armbian image to the SD card with safety checks and read-back verification.
# Must run elevated. Usage:
#   pwsh -File write-sd.ps1 -Image <path.img> -DiskNumber 7 -ExpectedSize 124675686400
param(
    [Parameter(Mandatory)] [string] $Image,
    [Parameter(Mandatory)] [int]    $DiskNumber,
    [Parameter(Mandatory)] [long]   $ExpectedSize
)
$ErrorActionPreference = 'Stop'
$log = Join-Path (Split-Path $Image) 'write-sd.log'
Start-Transcript -Path $log -Force | Out-Null
try {
    # --- safety checks: refuse unless this is exactly the SD card we identified ---
    $d = Get-Disk -Number $DiskNumber
    "Disk $DiskNumber : $($d.FriendlyName) bus=$($d.BusType) size=$($d.Size) boot=$($d.IsBoot) system=$($d.IsSystem)"
    if ($d.BusType -ne 'USB')        { throw "Disk $DiskNumber is not a USB device - refusing." }
    if ($d.Size -ne $ExpectedSize)   { throw "Disk $DiskNumber size $($d.Size) != expected $ExpectedSize - refusing." }
    if ($d.IsBoot -or $d.IsSystem)   { throw "Disk $DiskNumber is a boot/system disk - refusing." }
    $img = Get-Item $Image
    if ($img.Length -gt $d.Size)     { throw "Image is larger than the disk - refusing." }
    "Image: $($img.FullName) ($([math]::Round($img.Length/1MB)) MB)"

    # --- remove existing partitions so Windows releases the volumes ---
    if ($d.PartitionStyle -ne 'RAW') { Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false }
    Start-Sleep -Seconds 2

    # --- raw write in 4 MiB blocks (sector aligned) ---
    $bs = 4MB
    $buf = New-Object byte[] $bs
    $src = [IO.File]::OpenRead($img.FullName)
    $dst = New-Object IO.FileStream("\\.\PhysicalDrive$DiskNumber", [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite, $bs, [IO.FileOptions]::WriteThrough)
    $sha = [Security.Cryptography.SHA256]::Create()
    $done = 0L; $sw = [Diagnostics.Stopwatch]::StartNew()
    while (($n = $src.Read($buf, 0, $bs)) -gt 0) {
        if ($n % 512 -ne 0) { [Array]::Clear($buf, $n, $bs - $n); $n = [int]([math]::Ceiling($n / 512) * 512) }
        $dst.Write($buf, 0, $n)
        $hashLen = [int][math]::Min([long]$n, [long]($img.Length - $done))
        $null = $sha.TransformBlock($buf, 0, $hashLen, $null, 0)
        $done += $n
        if (($done / $bs) % 64 -eq 0) { "written $([math]::Round($done/1MB)) MB" }
    }
    $null = $sha.TransformFinalBlock(@(), 0, 0)
    $dst.Flush(); $src.Close(); $dst.Close()
    $imgHash = ([BitConverter]::ToString($sha.Hash) -replace '-').ToLower()
    "Write done in $([int]$sw.Elapsed.TotalSeconds) s. Image sha256: $imgHash"

    # --- read back exactly the image length and compare ---
    $rd = New-Object IO.FileStream("\\.\PhysicalDrive$DiskNumber", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, $bs)
    $sha2 = [Security.Cryptography.SHA256]::Create(); $left = $img.Length
    while ($left -gt 0) {
        $want = [int][math]::Min([long]$bs, [long]([math]::Ceiling($left / 512) * 512))
        $n = $rd.Read($buf, 0, $want); if ($n -le 0) { throw "Read-back ended early." }
        $use = [int][math]::Min([long]$n, [long]$left)
        $null = $sha2.TransformBlock($buf, 0, $use, $null, 0); $left -= $use
    }
    $null = $sha2.TransformFinalBlock(@(), 0, 0); $rd.Close()
    $cardHash = ([BitConverter]::ToString($sha2.Hash) -replace '-').ToLower()
    "Card  sha256: $cardHash"
    if ($cardHash -eq $imgHash) { "RESULT: VERIFIED OK" } else { "RESULT: MISMATCH" ; exit 2 }
    Update-Disk -Number $DiskNumber
}
catch { "RESULT: FAILED - $($_.Exception.Message)"; exit 1 }
finally { Stop-Transcript | Out-Null }
