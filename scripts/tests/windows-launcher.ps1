param(
    [Parameter(Mandatory)] [string] $ArchiveDirectory,
    [Parameter(Mandatory)] [string] $ReleaseTag
)

$ErrorActionPreference = 'Stop'
$launcherPath = Join-Path $PSScriptRoot '../launch.ps1'
$launcher = [scriptblock]::Create((Get-Content -Raw -LiteralPath $launcherPath))
$archiveRoot = (Resolve-Path -LiteralPath $ArchiveDirectory).Path
$repoUrl = 'https://github.com/jebarson-caleb/RevX/releases/download'
$assets = foreach ($suffix in '', '-boot-enabled') {
    $name = "nousb-${ReleaseTag}-x86_64-windows$suffix.zip"
    $hash = (Get-FileHash -LiteralPath (Join-Path $archiveRoot $name) -Algorithm SHA256).Hash.ToLowerInvariant()
    [ordered]@{ name = $name; state = 'uploaded'; digest = "sha256:$hash" }
}
$metadata = ConvertTo-Json -Depth 5 -InputObject @(
    @{ tag_name = 'v999.0.0'; draft = $true; published_at = '2099-01-01T00:00:00Z' }
    @{
        tag_name = $ReleaseTag
        draft = $false
        prerelease = $true
        published_at = '2026-12-20T00:00:00Z'
        body = 'x' * 40000
        assets = @($assets)
    }
    @{ tag_name = 'v1.0.0'; draft = $false; published_at = '2025-01-01T00:00:00Z' }
)

$state = @{ Requests = 0; Downloads = 0 }
function Invoke-WebRequest {
    param($Uri, $Headers, [switch] $UseBasicParsing, $MaximumRedirection, $TimeoutSec)
    if ($Uri -cne 'https://api.github.com/repos/jebarson-caleb/RevX/releases?per_page=100' -or
        -not $UseBasicParsing -or $MaximumRedirection -ne 0 -or $TimeoutSec -le 0) {
        throw 'Unexpected release metadata request.'
    }
    $state.Requests++
    $content = switch ($state.Requests % 3) {
        1 { '' }
        2 { '[{"tag_name":"v0.0.0' }
        0 { $metadata }
    }
    [pscustomobject]@{ Content = $content }
}
function curl.exe {
    $assetName = [IO.Path]::GetFileName($args[-1])
    if ($args[-1] -cne "$repoUrl/$ReleaseTag/$assetName" -or $assetName -cnotin $assets.name) {
        throw 'The launcher selected the wrong release or asset.'
    }
    $outputIndex = [Array]::IndexOf($args, '--output')
    if ($outputIndex -lt 0) { throw 'Expected an archive output path.' }
    $state.Downloads++
    Copy-Item -LiteralPath (Join-Path $archiveRoot $assetName) -Destination $args[$outputIndex + 1]
    $global:LASTEXITCODE = 0
}
# The mocked requests return empty and truncated metadata before the full response.
function Start-Sleep {
    param($Seconds)
    if ($Seconds -ne 1 -and $Seconds -ne 2) { throw 'Unexpected retry delay.' }
}
$tempRoot = [IO.Path]::GetTempPath()
$before = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'revx-*' | Sort-Object Name | ForEach-Object Name)
$safe = & $launcher -Doctor | ConvertFrom-Json
$boot = & $launcher -Doctor -BootEnabled | ConvertFrom-Json
if ($safe.real_boot_adapters -ne 'disabled' -or $boot.real_boot_adapters -ne 'compiled-in') {
    throw 'The launcher did not run the expected editions.'
}
$after = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'revx-*' | Sort-Object Name | ForEach-Object Name)
if ($state.Requests -ne 6 -or $state.Downloads -ne 2 -or ($before -join '|') -cne ($after -join '|')) {
    throw 'Expected three attempts per edition, two archive downloads, and temporary file cleanup.'
}
Write-Host 'PASS both editions recovered after empty and truncated metadata and cleaned up.'
