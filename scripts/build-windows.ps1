param([switch]$Test, [switch]$Capture)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Project = Join-Path $Root 'windows/CodexLiveView.Windows.csproj'
dotnet build $Project -c Release --ignore-failed-sources
if ($LASTEXITCODE -ne 0) { throw 'Windows build failed.' }
$Exe = Join-Path $Root 'windows/bin/Release/net48/CodexLiveView.Windows.exe'
if (-not (Test-Path $Exe)) { throw 'Windows executable missing.' }
$Dist = Join-Path $Root 'dist'
New-Item -ItemType Directory -Force $Dist | Out-Null
Copy-Item $Exe (Join-Path $Dist 'CodexLiveView.Windows.exe') -Force
if ($Test) {
    $Process = Start-Process -FilePath $Exe -ArgumentList '--self-test' -WorkingDirectory $Dist -PassThru -Wait
    if ($Process.ExitCode -ne 0) { throw "Windows self-tests failed ($($Process.ExitCode)). See dist/self-test-failure.txt." }
    Write-Host 'All Windows self-tests passed.'
}
if ($Capture) {
    $Showcase = Join-Path $Root 'docs/showcase'
    $Process = Start-Process -FilePath $Exe -ArgumentList @('--capture', ('"{0}"' -f $Showcase)) -WorkingDirectory $Dist -PassThru -Wait
    if ($Process.ExitCode -ne 0) { throw 'Showcase rendering failed.' }
}
Write-Host (Join-Path $Dist 'CodexLiveView.Windows.exe')
