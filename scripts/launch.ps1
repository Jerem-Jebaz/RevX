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
$metadataHeaders = @()
if ($env:REVX_GITHUB_TOKEN) {
    $metadataHeaders = @('--header', "Authorization: Bearer $env:REVX_GITHUB_TOKEN")
}
# Use curl's proxy settings, but read the response from a file. Windows
# PowerShell's native stdout capture can return partial or empty JSON.
$metadataPath = [IO.Path]::GetTempFileName()
try {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            [IO.File]::WriteAllText($metadataPath, '')
            curl.exe @curlOptions @metadataHeaders --max-time 20 --output $metadataPath "https://api.github.com/repos/$repo/releases?per_page=100"
            if ($LASTEXITCODE -ne 0) {
                throw "curl exit code $LASTEXITCODE"
            }
            $metadata = [IO.File]::ReadAllText($metadataPath)
            if ($metadata -notmatch '^\s*\[') {
                throw 'Expected a JSON array of releases.'
            }
            try {
                $releaseList = ConvertFrom-Json -InputObject $metadata -ErrorAction Stop
            } catch {
                throw 'GitHub returned invalid release JSON.'
            }
            break
        } catch {
            if ($attempt -eq 3) {
                throw "Could not read release metadata from GitHub: $($_.Exception.Message)"
            }
            Start-Sleep -Seconds $attempt
        }
    }
} finally {
    Remove-Item -LiteralPath $metadataPath -Force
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
