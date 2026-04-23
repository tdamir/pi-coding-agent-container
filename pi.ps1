param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$PiArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-SafeWorkspaceName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FolderName,
        [Parameter(Mandatory = $true)]
        [string]$FullPath
    )

    $safe = $FolderName.ToLowerInvariant()
    $safe = [regex]::Replace($safe, '[^a-z0-9-]+', '-')
    $safe = [regex]::Replace($safe, '-{2,}', '-')
    $safe = $safe.Trim('-')

    if ([string]::IsNullOrWhiteSpace($safe)) {
        $safe = 'workspace'
    }

    # Add a short path hash to avoid collisions (for example "api" in different parents)
    $hashBytes = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($FullPath.ToLowerInvariant()))
    $shortHash = ([System.BitConverter]::ToString($hashBytes)).Replace('-', '').Substring(0, 6).ToLowerInvariant()

    return "$safe-$shortHash"
}

function Get-WorkspaceMirrorPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AbsolutePath
    )

    # Convert Windows path like D:\folder1\folder2 to /mnt/d/folder1/folder2
    $normalized = $AbsolutePath.Replace('/', '\\')
    if ($normalized -notmatch '^[A-Za-z]:\\') {
        throw "Path format is not supported for workspace mirroring: $AbsolutePath"
    }

    $drive = $normalized.Substring(0, 1).ToLowerInvariant()
    $rest = $normalized.Substring(3).Trim('\\')

    if ([string]::IsNullOrWhiteSpace($rest)) {
        return "/mnt/$drive"
    }

    $segments = $rest -split '\\+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    # Preserve segment casing so paths like D:\Docker remain /mnt/d/Docker unchanged.
    $safeSegments = foreach ($segment in $segments) {
        $safeSegment = [regex]::Replace($segment, '[^A-Za-z0-9._-]+', '-')
        $safeSegment = [regex]::Replace($safeSegment, '-{2,}', '-')
        $safeSegment = $safeSegment.Trim('-')
        if ([string]::IsNullOrWhiteSpace($safeSegment)) { 'dir' } else { $safeSegment }
    }

    return "/mnt/$drive/$($safeSegments -join '/')"
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw 'Docker CLI was not found in PATH. Install Docker Desktop and ensure docker is available.'
}

$composeFile = Join-Path $PSScriptRoot 'docker-compose.yml'
if (-not (Test-Path -LiteralPath $composeFile)) {
    throw "Compose file not found: $composeFile"
}

$currentPath = (Resolve-Path -LiteralPath (Get-Location).Path).Path
$leafName = Split-Path -Path $currentPath -Leaf
$workspaceName = Get-SafeWorkspaceName -FolderName $leafName -FullPath $currentPath
$workspaceMirrorPath = Get-WorkspaceMirrorPath -AbsolutePath $currentPath

$env:WORKSPACE_HOST_PATH = $currentPath
$env:WORKSPACE_MIRROR_PATH = $workspaceMirrorPath
$env:COMPOSE_PROJECT_NAME = "pi-$workspaceName"

Write-Host "Starting pi-agent for workspace '$workspaceName'"
Write-Host "Host path: $currentPath"
Write-Host "Container path: $workspaceMirrorPath"

$dockerArgs = @('compose', '-f', $composeFile, 'run', '--rm', 'pi-agent') + $PiArgs
& docker @dockerArgs
$exitCode = $LASTEXITCODE

if ($exitCode -ne 0) {
    exit $exitCode
}
