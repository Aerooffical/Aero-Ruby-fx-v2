# Builds all ten plug-ins and copies the .wasm files to dist\Aero-Ruby-v2.
$ErrorActionPreference = 'Stop'

$plugins = @(
    'acc_cc_grade',
    'acc_halation',
    'acc_film_glow',
    'acc_lens_glint',
    'acc_edge_grunge',
    'r_deep_glow',
    'r_zoom_blur',
    'r_shake',
    'r_vector_blur',
    'r_chroma_warp'
)

Push-Location $PSScriptRoot
try {
    cargo build --target wasm32-unknown-unknown --release
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build failed (exit $LASTEXITCODE). If the target is missing: rustup target add wasm32-unknown-unknown"
    }

    $target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $PSScriptRoot 'target' }
    $release = Join-Path $target 'wasm32-unknown-unknown\release'
    $dist = Join-Path $PSScriptRoot 'dist\Aero-Ruby-v2'
    New-Item -ItemType Directory -Force -Path $dist | Out-Null

    foreach ($name in $plugins) {
        Copy-Item -LiteralPath (Join-Path $release "$name.wasm") -Destination $dist -Force
    }
    Write-Host "Copied $($plugins.Count) plug-ins to $dist"
}
finally {
    Pop-Location
}
