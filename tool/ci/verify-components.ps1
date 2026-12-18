#Requires -Version 5.1
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$ShowDirectory,
  [string]$HelperDirectory,
  [Parameter(Mandatory)][string]$SelectionPath,
  [string]$ReceiptPath,
  [ValidateSet('windows-x64','android-arm64-v8a','macos-arm64')][string]$Target = 'windows-x64'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
if (-not $ReceiptPath) { $ReceiptPath = Join-Path $root 'build/actions-test/components.json' }
$selection = Get-Content -LiteralPath $SelectionPath -Raw -Encoding utf8 | ConvertFrom-Json
if ($selection.schemaVersion -ne 1) { throw 'Invalid dependency selection schema.' }
$config = Get-Content -LiteralPath (Join-Path $root 'config/actions-dependencies.json') -Raw -Encoding utf8 | ConvertFrom-Json
$platform = $config.show.targets.$Target
if ($selection.show.repository -cne $config.show.repository -or
    ($selection.show.PSObject.Properties['target'] -and $selection.show.target -cne $Target) -or
    ($selection.show.PSObject.Properties['artifactName'] -and $selection.show.artifactName -cne $platform.artifact)) {
  throw 'Show selection does not match the configured repository or platform.'
}
function Test-Component([string]$Directory, [string]$Component, [string]$EntryPoint, $Expected, [string]$PlatformTarget) {
  $Directory = (Resolve-Path -LiteralPath $Directory).Path
  $items = @(Get-Item -LiteralPath $Directory -Force) + @(Get-ChildItem -LiteralPath $Directory -Recurse -Force)
  if (@($items | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) {
    throw 'Dependency artifact must not contain filesystem links.'
  }
  $manifestPath = Join-Path $Directory 'component-manifest.json'
  $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8 | ConvertFrom-Json
  $source = if ($Expected.PSObject.Properties.Name -contains 'source') { [string]$Expected.source } else { 'actions' }
  if ($manifest.schemaVersion -ne 1 -or $manifest.component -cne $Component -or
      $manifest.target -cne $PlatformTarget -or $manifest.entryPoint -cne $EntryPoint -or
      $manifest.source.repository -cne $Expected.repository) {
    throw "Artifact identity does not match the selected build: $Component"
  }
  if ($source -ceq 'actions') {
    if ($manifest.source.commit -cne $Expected.commit -or
        [string]$manifest.build.runId -cne [string]$Expected.runId -or
        [string]$manifest.build.runAttempt -cne [string]$Expected.runAttempt) {
      throw "Artifact identity does not match the selected Actions build: $Component"
    }
  } elseif ($source -ceq 'release' -and $Component -ceq 'chunk-helper') {
    if ($manifest.source.commit -notmatch '^[a-fA-F0-9]{40}$' -or
        [string]$manifest.build.runId -notmatch '^[1-9][0-9]*$' -or
        [string]$manifest.build.runAttempt -notmatch '^[1-9][0-9]*$') {
      throw "Release artifact does not contain a valid Actions build identity: $Component"
    }
  } else {
    throw "Unsupported dependency source: $source"
  }
  if ($Component -ceq 'show' -and (@($manifest.files).Count -ne 1 -or $manifest.files[0].path -cne $EntryPoint)) {
    throw 'Show artifact must list only its host library.'
  }
  $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($file in @($manifest.files)) {
    if ([string]::IsNullOrWhiteSpace($file.path) -or $file.path -match '(^/|\\|:|[\x00-\x1f]|(^|/)\.{1,2}(/|$))' -or
        -not $known.Add($file.path) -or $file.path -ieq 'component-manifest.json' -or
        $file.sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw "Invalid/duplicate artifact path or hash: $Component" }
    $path = Join-Path $Directory $file.path
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-Item -LiteralPath $path).Length -ne $file.size -or
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ine $file.sha256) {
      throw "Artifact file differs from manifest: $Component/$($file.path)"
    }
  }
  $actual = @($items | Where-Object { -not $_.PSIsContainer -and $_.FullName -ine $manifestPath })
  if ($actual.Count -ne $known.Count -or -not $known.Contains($EntryPoint)) { throw "Artifact has missing/unlisted files: $Component" }
  return [IO.Path]::GetFullPath((Join-Path $Directory $EntryPoint))
}
$show = Test-Component $ShowDirectory 'show' $platform.entryPoint $selection.show $Target
if ($Target -eq 'windows-x64') {
  if (-not $HelperDirectory) { throw 'Windows packaging requires -HelperDirectory.' }
  $helper = Test-Component $HelperDirectory 'chunk-helper' 'ChunK Helper.exe' $selection.helper 'windows-x64'
  Import-Module (Join-Path $root 'engine/scripts/show_host_input.psm1') -DisableNameChecking
  Import-Module (Join-Path $root 'engine/scripts/chunk_helper_input.psm1') -DisableNameChecking
  $null = Resolve-KirakaraShowHostInput -Path $show
  $helperRoot = Split-Path -Parent $helper
  $null = Resolve-KirakaraChunKHelperInput -Directory $helperRoot
  $env:KIRAKARA_SHOW_HOST_DLL = $show
  $env:KIRAKARA_CHUNK_HELPER_ROOT = $helperRoot
  if ($env:GITHUB_ENV) {
    [IO.File]::AppendAllText($env:GITHUB_ENV,
      "KIRAKARA_SHOW_HOST_DLL=$show`nKIRAKARA_CHUNK_HELPER_ROOT=$helperRoot`n", [Text.UTF8Encoding]::new($false))
  }
} else {
  $variable = if ($Target -eq 'android-arm64-v8a') { 'KIRAKARA_SHOW_HOST_SO' } else { 'KIRAKARA_SHOW_HOST_DYLIB' }
  [Environment]::SetEnvironmentVariable($variable, $show, 'Process')
  if ($env:GITHUB_ENV) {
    [IO.File]::AppendAllText($env:GITHUB_ENV,
      "$variable=$show`n", [Text.UTF8Encoding]::new($false))
  }
}
$null = New-Item -ItemType Directory -Path (Split-Path -Parent ([IO.Path]::GetFullPath($ReceiptPath))) -Force
[IO.File]::WriteAllText([IO.Path]::GetFullPath($ReceiptPath),
  ($selection | ConvertTo-Json -Depth 10) + "`n", [Text.UTF8Encoding]::new($false))
Write-Host "Verified prebuilt components for $Target."
