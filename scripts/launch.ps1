param(
    [switch] $BootEnabled,
    [switch] $Doctor
)

$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) {
    throw 'Unknown option. Use -BootEnabled or -Doctor.'
}
$osArch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
$isX64Windows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and
    [Environment]::Is64BitOperatingSystem -and (
        $osArch -eq 'X64' -or (
            $null -eq $osArch -and (
                $env:PROCESSOR_ARCHITEW6432 -eq 'AMD64' -or
                (-not $env:PROCESSOR_ARCHITEW6432 -and $env:PROCESSOR_ARCHITECTURE -eq 'AMD64')
            )
        )
    )
if (-not $isX64Windows) {
    throw 'This launcher requires x64 Windows.'
}

$repo = 'jebarson-caleb/RevX'
$curlOptions = @('-q', '--fail', '--silent', '--show-error', '--location', '--proto', '=https', '--proto-redir', '=https')
$metadataHeaders = @{ Accept = 'application/vnd.github+json' }
if ($env:REVX_GITHUB_TOKEN) {
    $metadataHeaders.Authorization = "Bearer $env:REVX_GITHUB_TOKEN"
}
$metadataRequest = @{
    Uri = "https://api.github.com/repos/$repo/releases?per_page=100"
    Headers = $metadataHeaders
    UseBasicParsing = $true
    MaximumRedirection = 0
    TimeoutSec = 20
    ErrorAction = 'Stop'
}
# Keep the JSON response in PowerShell. Native stdout capture can yield partial or
# empty metadata in Windows PowerShell even when curl reports a successful exit.
for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
        $response = Invoke-WebRequest @metadataRequest
        if ([string]$response.Content -notmatch '^\s*\[') {
            throw 'Expected a JSON array of releases.'
        }
        try {
            $releaseList = ConvertFrom-Json -InputObject $response.Content -ErrorAction Stop
        } catch {
            throw 'GitHub returned invalid release JSON.'
        }
        break
    } catch {
        $errorResponse = $_.Exception.PSObject.Properties['Response']
        $status = 0
        if ($errorResponse -and $errorResponse.Value) {
            $status = [int]$errorResponse.Value.StatusCode
        }
        $permanentFailure = $status -ge 400 -and $status -lt 500 -and $status -ne 408
        if ($attempt -eq 3 -or $permanentFailure) {
            throw "Could not read release metadata from GitHub: $($_.Exception.Message)"
        }
        Start-Sleep -Seconds $attempt
    }
}
$latest = $releaseList |
    Where-Object { -not $_.draft -and $_.published_at } |
    Sort-Object -Property { [datetimeoffset] $_.published_at } -Descending |
    Select-Object -First 1
if (-not $latest) {
    throw 'No published RevX release was found.'
}
$release = $latest.tag_name
if ($release -cnotmatch '^v[0-9][a-zA-Z0-9._-]*$') {
    throw 'The published release has an invalid tag.'
}

$edition = ''
if ($BootEnabled) {
    $edition = '-boot-enabled'
}
$package = "nousb-${release}-x86_64-windows${edition}"
$assetName = "$package.zip"
$asset = $latest.assets | Where-Object { $_.name -ceq $assetName -and $_.state -eq 'uploaded' }
if ($asset.digest -cnotmatch '^sha256:[0-9a-f]{64}$') {
    throw "Release $release has no verifiable $assetName archive."
}
$sha256 = $asset.digest.Substring(7)
$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("revx-" + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $tempDir | Out-Null

try {
    $archive = Join-Path $tempDir $assetName
    curl.exe @curlOptions --output $archive "https://github.com/$repo/releases/download/$release/$assetName"
    if ($LASTEXITCODE -ne 0) {
        throw "RevX archive download failed (curl exit code $LASTEXITCODE)."
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        throw "SHA-256 verification failed for $assetName."
    }
    Expand-Archive -LiteralPath $archive -DestinationPath $tempDir
    $appDir = Join-Path $tempDir $package

    if ($Doctor) {
        & (Join-Path $appDir 'nousb.exe') --json doctor
        if ($LASTEXITCODE -ne 0) {
            throw "RevX doctor failed (exit code $LASTEXITCODE)."
        }
    } else {
        $desktop = @{
            FilePath = Join-Path $appDir 'nousb-desktop.exe'
            Wait = $true
            PassThru = $true
        }
        if ($BootEnabled) {
            $desktop.Verb = 'RunAs'
        }
        $process = Start-Process @desktop
        if ($process.ExitCode -ne 0) {
            throw "RevX desktop failed (exit code $($process.ExitCode))."
        }
    }
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force
}
