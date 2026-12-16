param([switch]$TypographyProbe)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') {
    throw 'Build the MSI on Windows with the MSVC C++ build tools installed.'
}

$desktop = Split-Path $PSScriptRoot -Parent
$root = Split-Path $desktop -Parent
$target = 'x86_64-pc-windows-msvc'
$budgetBytes = 20000000

# From desktop/, so the target goes to the toolchain pinned in rust-toolchain.toml.
Push-Location $desktop
try { rustup target add $target } finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "Could not install the Rust target $target." }

npm.cmd --prefix (Join-Path $root 'web') ci --no-audit --no-fund
if ($LASTEXITCODE -ne 0) { throw 'Installing web dependencies failed.' }

$originalTarget = $env:CARGO_TARGET_DIR
if ($TypographyProbe -and -not $env:CARGO_TARGET_DIR) {
    $env:CARGO_TARGET_DIR = Join-Path $desktop 'target/typography-probe'
}
Push-Location (Join-Path $desktop 'app')
try {
    # Tauri runs the frontend build hook before invoking Cargo.
    $argsForBuild = @('build', '--ci', '--target', $target)
    if ($TypographyProbe) {
        $argsForBuild += @('--features', 'pdf-spike', '--config', (Join-Path $desktop 'app/tauri.typography-probe.conf.json'))
    }
    npm.cmd exec --yes --package '@tauri-apps/cli@2.12.4' -- tauri @argsForBuild -- --locked
    if ($LASTEXITCODE -ne 0) { throw 'The Windows desktop build failed.' }

    $targetDir = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $desktop 'target' }
    $release = Join-Path (Join-Path $targetDir $target) 'release'
    $binary = Get-Item (Join-Path $release 'monterrey.exe')
    $installers = @(Get-ChildItem (Join-Path $release 'bundle/msi') -File -Filter '*.msi')
    if ($installers.Count -eq 0) { throw 'Tauri did not produce a Windows Installer package.' }

    foreach ($file in @($binary) + $installers) {
        Write-Host ('{0}: {1:N2} MB' -f $file.FullName, ($file.Length / 1000000))
        if ($file.Length -gt $budgetBytes) { throw "$($file.Name) exceeds the 20 MB size budget." }
    }
}
finally {
    Pop-Location
    $env:CARGO_TARGET_DIR = $originalTarget
}
