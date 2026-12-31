$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$letter=$env:SystemDrive.TrimEnd(':')
if ($letter -ne "C" -or @(Get-Disk).Count -ne 1){throw "Requires one Windows disk and C:"}
$p=Get-Partition -DriveLetter $letter
$d=Get-Disk -Number $p.DiskNumber
$v=Get-Volume -DriveLetter $letter
if (!$p.IsBoot -or !$d.IsBoot -or !$d.IsSystem -or $d.PartitionStyle -ne 'GPT' -or $d.LogicalSectorSize -ne 512 -or $v.FileSystem -ne 'NTFS' -or $v.HealthStatus -ne 'Healthy' -or $d.HealthStatus -ne 'Healthy' -or $d.IsReadOnly -or $d.BusType -in 'USB','iSCSI','Spaces','File Backed Virtual') {throw 'Needs a healthy local GPT Windows system disk with NTFS and 512-byte logical sectors.'}
if (!$p.Guid -or !$d.Guid -or $p.Size % 1MB -or $p.Offset % 1MB) {throw 'Missing GPT identifiers or nonaligned system volume.'}
$space=8GB
$newSize=$p.Size-$space
if($v.SizeRemaining -lt 16GB -or $newSize -lt 32GB){throw 'Need 16 GiB free and at least 32 GiB remaining on the Windows partition.'}
$bit=Get-BitLockerVolume -MountPoint $env:SystemDrive
if ($env:REVX_LAYOUT) {
    for($i=0; $i -lt 180 -and $bit.VolumeStatus -eq 'EncryptionInProgress'; $i++){
        Start-Sleep 10
        $bit=Get-BitLockerVolume -MountPoint $env:SystemDrive
    }
}
# Only preview may proceed while encryption is still running.
if ($bit.VolumeStatus -notin 'FullyEncrypted','FullyDecrypted' -and
    ($env:REVX_LAYOUT -or $bit.VolumeStatus -ne 'EncryptionInProgress')) {
    throw 'Encryption status is unknown or changing.'
}
$parts=Get-Partition -DiskNumber $d.Number
if($parts | Where-Object {$_.GptType -eq '{0fc63daf-8483-4772-8e79-3d69d8477de4}'}){throw 'Existing Linux data partition detected. Automatic staging is only for Windows-only layouts.'}
$id="$($d.Guid)|$($d.Number)|$($p.Guid)|$($p.PartitionNumber)|$($p.Offset)|$($p.Size)"
if (!$env:REVX_LAYOUT) { Write-Output $id; exit }
if ($id -ne $env:REVX_LAYOUT) {throw 'Partition layout changed since preview.'}
$limits=Get-PartitionSupportedSize -DriveLetter $letter
$current=Get-Partition -DriveLetter $letter
$currentDisk=Get-Disk -Number $current.DiskNumber
$currentVolume=Get-Volume -DriveLetter $letter
if ($currentDisk.Guid -ne $d.Guid -or $current.DiskNumber -ne $p.DiskNumber -or
    $current.Guid -ne $p.Guid -or $current.Offset -ne $p.Offset -or $current.Size -ne $p.Size -or
    $currentDisk.HealthStatus -ne 'Healthy' -or $currentVolume.HealthStatus -ne 'Healthy' -or
    $currentVolume.SizeRemaining -lt 16GB) {throw 'Disk or available space changed during preparation.'}
if(!$limits.SizeMin -or $newSize -lt $limits.SizeMin){throw 'Windows cannot safely release 8 GiB of contiguous space.'}
$offset=$p.Offset+$newSize
$parts | Select-Object DiskNumber,PartitionNumber,Offset,Size,GptType,Guid | ConvertTo-Json | Set-Content -LiteralPath $env:REVX_BACKUP -Encoding UTF8
Resize-Partition -InputObject $p -Size $newSize -ErrorAction Stop
$after=Get-Partition -DriveLetter $letter
if($after.Guid -ne $p.Guid -or $after.Size -ne $newSize -or $after.Offset+$after.Size -ne $offset){throw 'Unexpected Windows volume size after resize. Stopping.'}
$type='{0fc63daf-8483-4772-8e79-3d69d8477de4}'
$target=New-Partition -DiskNumber $d.Number -Offset $offset -Size $space -GptType $type -ErrorAction Stop
$t=Get-Partition -DiskNumber $d.Number -PartitionNumber $target.PartitionNumber
if (!$t.Guid -or $t.Guid -in $parts.Guid -or $t.IsBoot -or $t.IsSystem -or $t.Offset -ne $offset -or $t.Size -ne $space -or $t.GptType -ne $type -or (Get-Disk -Number $d.Number).Guid -ne $d.Guid) {throw 'New partition failed identity verification.'}
Write-Output "$($d.Number)|$($t.PartitionNumber)|$offset|$($t.Guid)"
