$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  $core = "third_party\waydir_core\windows\waydir_core.dll"
  $sources = @(git ls-files --cached --others --exclude-standard rust/waydir_core) + "pubspec.yaml"
  $built = if (Test-Path $core) { (Get-Item $core).LastWriteTime } else { [DateTime]::MinValue }
  $changed = @($sources | Where-Object { (Test-Path $_) -and (Get-Item $_).LastWriteTime -gt $built })
  if ($changed.Count -gt 0) {
    Write-Host "waydir_core is out of date ($($changed[0])), building it"
    & "$PSScriptRoot\build_waydir_core_windows.ps1" -KeepPdfium
  } else {
    Write-Host "waydir_core is up to date"
  }

  $version = (git describe --tags --always --dirty).Trim()
  $branch = (git rev-parse --abbrev-ref HEAD).Trim()
  $commit = (git rev-parse HEAD).Trim()
  $date = Get-Date -Format 'yyyy-MM-dd'
  $env:WAYDIR_PERSONAL_LABEL = "$version, $branch, $date"
  flutter build windows --release `
    "--dart-define=WAYDIR_PERSONAL_VERSION=$version" `
    "--dart-define=WAYDIR_PERSONAL_BRANCH=$branch" `
    "--dart-define=WAYDIR_PERSONAL_COMMIT=$commit" `
    "--dart-define=WAYDIR_PERSONAL_BUILD_DATE=$date" `
    @args
  exit $LASTEXITCODE
} finally {
  Pop-Location
}
