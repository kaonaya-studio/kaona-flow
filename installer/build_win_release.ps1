# =============================================================================
# Kaona Speech — Standalone Windows x64 Release & NSIS Packager
# =============================================================================
# Usage:
#   powershell -ExecutionPolicy Bypass -File installer\build_win_release.ps1
#
# Outputs in dist-release\:
#   - win-unpacked\Kaona Speech.exe        (self-contained Electron + Engine + uv.exe)
#   - Kaona-Speech-Setup-<version>.exe     (15-language NSIS installer if makensis present)
#   - Kaona-Speech-<version>-windows-x86_64.zip
#   - Kaona-Speech-<version>.sha256
#
# Optional Authenticode Code Signing:
#   Set $env:KAONA_WIN_CERT_PFX and $env:KAONA_WIN_CERT_PASSWORD before running.
# =============================================================================

param(
  [switch]$SkipFrontendBuild = $false,
  [switch]$SkipZip = $false,
  # Microsoft Store build (npm run dist:msix): win-unpacked only, no NSIS Setup.exe.
  [switch]$SkipInstaller = $false
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$DesktopDir = Join-Path $RepoRoot "apps\desktop"
$EngineDir = Join-Path $RepoRoot "engine"
$OutRoot = Join-Path $RepoRoot "dist-release"
$UnpackedDir = Join-Path $OutRoot "win-unpacked"

$PkgJson = Get-Content (Join-Path $DesktopDir "package.json") -Raw | ConvertFrom-Json
$Version = $PkgJson.version
if (-not $Version) { throw "Missing version in apps/desktop/package.json" }

Write-Host "=== Kaona Speech v$Version — Windows x64 Release Builder ===" -ForegroundColor Cyan

# 1. Build React + TypeScript Frontend
if (-not $SkipFrontendBuild) {
  Write-Host "[1/6] Building Desktop Renderer (TypeScript + Vite)..." -ForegroundColor Yellow
  Push-Location $DesktopDir
  try {
    & npm run build
    if ($LASTEXITCODE -ne 0) { throw "Desktop build failed (exit $LASTEXITCODE)" }
  } finally {
    Pop-Location
  }
}

# 2. Prepare clean win-unpacked staging directory
Write-Host "[2/6] Staging Electron runtime -> $UnpackedDir..." -ForegroundColor Yellow
if (Test-Path $UnpackedDir) {
  Remove-Item -Recurse -Force $UnpackedDir
}
New-Item -ItemType Directory -Force -Path $UnpackedDir | Out-Null

$ElectronDist = Join-Path $DesktopDir "node_modules\electron\dist"
if (-not (Test-Path (Join-Path $ElectronDist "electron.exe"))) {
  throw "Electron runtime not found at $ElectronDist. Run 'npm install' in apps/desktop first."
}
Copy-Item -Path (Join-Path $ElectronDist "*") -Destination $UnpackedDir -Recurse -Force
$MainExePath = Join-Path $UnpackedDir "Kaona Speech.exe"
Rename-Item -Path (Join-Path $UnpackedDir "electron.exe") -NewName "Kaona Speech.exe"
if (Test-Path (Join-Path $UnpackedDir "KaonaSpeech.exe")) {
  Remove-Item -Force (Join-Path $UnpackedDir "KaonaSpeech.exe")
}

# Embed official Kaona Speech Orb icon (.ico) & Win32 version metadata into Kaona Speech.exe
$RceditExe = Join-Path $DesktopDir "node_modules\rcedit\bin\rcedit-x64.exe"
$IconIco = Join-Path $DesktopDir "electron\icon.ico"
if ((Test-Path $RceditExe) -and (Test-Path $IconIco)) {
  Write-Host "  -> Embedding official Kaona Speech Orb icon & PE metadata via rcedit..." -ForegroundColor Green
  & $RceditExe $MainExePath `
    --set-icon $IconIco `
    --set-version-string "ProductName" "Kaona Flow" `
    --set-version-string "FileDescription" "Kaona Flow — AI Voice Dictation & Studio" `
    --set-version-string "CompanyName" "Kaonaya" `
    --set-version-string "LegalCopyright" "© Lucas Moreau (Kaonaya)" `
    --set-version-string "InternalName" "Kaona Speech" `
    --set-version-string "OriginalFilename" "Kaona Speech.exe" `
    --set-file-version $Version `
    --set-product-version $Version
  if ($LASTEXITCODE -ne 0) { throw "rcedit failed on $MainExePath" }
}

$DefaultAsar = Join-Path $UnpackedDir "resources\default_app.asar"
if (Test-Path $DefaultAsar) {
  Remove-Item -Force $DefaultAsar
}

# 3. Stage Electron Main + Prebuilt Renderer into resources\app
Write-Host "[3/6] Packaging Desktop App bundle -> resources\app..." -ForegroundColor Yellow
$AppBundleDir = Join-Path $UnpackedDir "resources\app"
New-Item -ItemType Directory -Force -Path (Join-Path $AppBundleDir "electron") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $AppBundleDir "dist") | Out-Null

$ProdPkg = [ordered]@{
  name = $PkgJson.name
  productName = "Kaona Speech"
  version = $Version
  description = $PkgJson.description
  author = $PkgJson.author
  main = "electron/main.cjs"
}
($ProdPkg | ConvertTo-Json -Depth 4) | Set-Content -Path (Join-Path $AppBundleDir "package.json") -Encoding UTF8

Copy-Item -Path (Join-Path $DesktopDir "electron\*") -Destination (Join-Path $AppBundleDir "electron") -Recurse -Force
Copy-Item -Path (Join-Path $DesktopDir "dist\*") -Destination (Join-Path $AppBundleDir "dist") -Recurse -Force

# resources\app -> resources\app.asar, then the Electron fuses (no RunAsNode, no NODE_OPTIONS or
# --inspect, app loaded only from app.asar). After rcedit and before any Authenticode signing:
# flipping a fuse rewrites the exe.
Push-Location $DesktopDir
try {
  & node scripts\pack-app.mjs pack (Join-Path $UnpackedDir "resources") $MainExePath
  if ($LASTEXITCODE -ne 0) { throw "pack-app.mjs pack failed (exit $LASTEXITCODE)" }
  & node scripts\pack-app.mjs verify (Join-Path $UnpackedDir "resources") $MainExePath
  if ($LASTEXITCODE -ne 0) { throw "pack-app.mjs verify failed (exit $LASTEXITCODE)" }
} finally {
  Pop-Location
}

# 4. Stage Python Backend Engine + uv.exe bootstrapper into resources\engine & resources\bin
Write-Host "[4/6] Staging Python Engine & uv bootstrapper -> resources\engine..." -ForegroundColor Yellow
$ResourcesEngineDir = Join-Path $UnpackedDir "resources\engine"
$ResourcesBinDir = Join-Path $UnpackedDir "resources\bin"
New-Item -ItemType Directory -Force -Path $ResourcesEngineDir | Out-Null
New-Item -ItemType Directory -Force -Path $ResourcesBinDir | Out-Null

# Robocopy engine excluding virtualenv, caches, tests, and local runtime/user data directories
$RoboArgs = @(
  $EngineDir,
  $ResourcesEngineDir,
  "/E",
  "/NFL", "/NDL", "/NJH", "/NJS", "/NP",
  "/XD", ".venv", "__pycache__", ".pytest_cache", ".mypy_cache", "tests", "build", "dist", "data",
  "/XF", "*.pyc", "*.pyo", "*.db", "*.db-wal", "*.db-shm", "*.sqlite", "*.sqlite-wal", "*.sqlite-shm", "secrets.dpapi", ".env", ".env.*"
)
& robocopy @RoboArgs | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy engine failed with code $LASTEXITCODE" }

# Bundle lightweight public neural speech-enhancer weights (523 KB GTCRN) without user data
$GtcrnSrc = Join-Path $EngineDir "data\studio_voice\gtcrn_simple.onnx"
if (Test-Path $GtcrnSrc) {
  $GtcrnDstDir = Join-Path $ResourcesEngineDir "data\studio_voice"
  New-Item -ItemType Directory -Force -Path $GtcrnDstDir | Out-Null
  Copy-Item -Path $GtcrnSrc -Destination (Join-Path $GtcrnDstDir "gtcrn_simple.onnx") -Force
}

# Pont natif pour coller dans les fenêtres administrateur. Compilé ici (Rust, sans
# dépendance), livré à côté de engine\win32\uipi_bridge.py, puis copié dans Program Files par
# l'app au moment où l'utilisateur active le pont (une demande UAC).
$BridgeDir = Join-Path $RepoRoot "native\uipi-bridge"
$Cargo = Get-Command cargo.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue
if (-not $Cargo) { throw "cargo.exe introuvable : installe Rust (https://rustup.rs) pour compiler native\uipi-bridge." }
# La variable de port de test ne doit jamais atteindre une version publiée.
Remove-Item Env:KAONA_UIPI_TEST_PORT -ErrorAction SilentlyContinue
Push-Location $BridgeDir
try {
  & $Cargo build --release --locked
  if ($LASTEXITCODE -ne 0) { throw "Compilation du pont UIPI échouée (exit $LASTEXITCODE)" }
} finally {
  Pop-Location
}
$BridgeExe = Join-Path $BridgeDir "target\release\KaonaUipiBridge.exe"
if (-not (Test-Path $BridgeExe)) { throw "KaonaUipiBridge.exe absent après compilation" }
$BridgeDst = Join-Path $ResourcesEngineDir "win32\KaonaUipiBridge.exe"
Copy-Item -Path $BridgeExe -Destination $BridgeDst -Force
Write-Host "  -> Pont UIPI natif compilé -> $BridgeDst" -ForegroundColor Green

$BuildStamp = "$Version-" + (Get-Date -Format "yyyyMMddHHmmss")
Set-Content -Path (Join-Path $UnpackedDir "resources\engine-build.txt") -Value $BuildStamp -Encoding UTF8

# Locate or fetch standalone uv.exe for zero-dependency Python 3.12 runtime provisioning on target PCs
$UvCandidates = @(
  (Get-Command uv.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
  (Join-Path $HOME ".local\bin\uv.exe"),
  (Join-Path $HOME ".cargo\bin\uv.exe"),
  (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links\uv.exe")
) | Where-Object { $_ -and (Test-Path $_) }

# Version de uv épinglée (plus de téléchargement « latest » sans vérification).
# Même valeur dans apps/macos/build_full_app.sh et installer/build_linux_release.sh.
$UvVersion = "0.11.7"
$TargetUv = Join-Path $ResourcesBinDir "uv.exe"
$PickedUv = $null
foreach ($Cand in $UvCandidates) {
  $Ver = (& $Cand --version 2>$null) -join " "
  if ($Ver -match "^uv $([regex]::Escape($UvVersion))( |$)") { $PickedUv = $Cand; break }
}
if (-not $PickedUv) {
  throw "uv $UvVersion introuvable (trouvé : $($UvCandidates -join ', ')). Lance 'uv self update $UvVersion', ou change `$UvVersion dans les trois scripts de build."
}
Copy-Item -Path $PickedUv -Destination $TargetUv -Force
$UvHash = (Get-FileHash -Path $TargetUv -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "  -> uv $UvVersion livré depuis $PickedUv (sha256:$($UvHash.Substring(0, 16))...)" -ForegroundColor Green

# Le moteur s'installe depuis un fichier verrouillé ; il doit être à jour.
$LockFile = Join-Path $ResourcesEngineDir "requirements.lock.txt"
if (-not (Test-Path $LockFile)) { throw "engine\requirements.lock.txt absent : lance 'python installer\lock_requirements.py'." }
if ((Get-Item (Join-Path $EngineDir "requirements.txt")).LastWriteTimeUtc -gt (Get-Item (Join-Path $EngineDir "requirements.lock.txt")).LastWriteTimeUtc) {
  Write-Warning "engine\requirements.txt est plus récent que requirements.lock.txt : relance 'python installer\lock_requirements.py'."
}

# Optional Authenticode Signing (Executable)
function Invoke-OptionalSign([string]$FilePath) {
  if (-not $env:KAONA_WIN_CERT_PFX -or -not (Test-Path $env:KAONA_WIN_CERT_PFX)) { return }
  $SignTool = Get-Command signtool.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue
  if (-not $SignTool) {
    Write-Warning "KAONA_WIN_CERT_PFX set, but signtool.exe not found on PATH."
    return
  }
  Write-Host "  -> Signing $FilePath with Authenticode SHA-256..." -ForegroundColor Cyan
  $SignArgs = @("sign", "/fd", "SHA256", "/tr", "http://timestamp.digicert.com", "/td", "SHA256", "/f", $env:KAONA_WIN_CERT_PFX)
  if ($env:KAONA_WIN_CERT_PASSWORD) { $SignArgs += @("/p", $env:KAONA_WIN_CERT_PASSWORD) }
  $SignArgs += $FilePath
  & $SignTool @SignArgs
  if ($LASTEXITCODE -ne 0) { throw "Authenticode signing failed for $FilePath" }
}

Invoke-OptionalSign (Join-Path $UnpackedDir "Kaona Speech.exe")
Invoke-OptionalSign $BridgeDst

# 5. Compile NSIS Setup .exe (if makensis is installed) + Portable/OTA .zip
Write-Host "[5/6] Building NSIS Installer & Portable Archive..." -ForegroundColor Yellow
$SetupExe = Join-Path $OutRoot "Kaona-Flow-Setup-$Version.exe"
$MakensisCandidates = @(
  (Get-Command makensis.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
  (Join-Path $env:LOCALAPPDATA "tauri\NSIS\makensis.exe"),
  (Join-Path $env:LOCALAPPDATA "tauri\NSIS\Bin\makensis.exe"),
  "C:\Program Files (x86)\NSIS\makensis.exe",
  "C:\Program Files\NSIS\makensis.exe"
) | Where-Object { $_ -and (Test-Path $_) }

$Artifacts = @()

if ($SkipInstaller) {
  Write-Host "  -> -SkipInstaller: no NSIS Setup.exe (Microsoft Store build)." -ForegroundColor DarkYellow
} elseif ($MakensisCandidates.Count -gt 0) {
  $Makensis = $MakensisCandidates[0]
  $NsiScript = Join-Path $PSScriptRoot "kaona-speech.nsi"
  $NsisArgs = @("/DVERSION=$Version", "/DSOURCE_DIR=$UnpackedDir", "/DOUT_FILE=$SetupExe")
  # Site address of the private build, from apps\desktop\.env.local (ignored by git); none otherwise.
  $LocalEnvFile = Join-Path $DesktopDir ".env.local"
  if (Test-Path $LocalEnvFile) {
    $RelayLine = Get-Content $LocalEnvFile | Where-Object { $_ -match '^\s*VITE_KAONA_RELAY_URL\s*=' } | Select-Object -First 1
    if ($RelayLine) { $NsisArgs += "/DAPP_URL=" + (($RelayLine -split '=', 2)[1]).Trim() }
  }
  & $Makensis @NsisArgs $NsiScript
  if ($LASTEXITCODE -ne 0) { throw "NSIS compilation failed (exit $LASTEXITCODE)" }
  Invoke-OptionalSign $SetupExe
  $Artifacts += $SetupExe
  Write-Host "  -> NSIS Installer ready: $SetupExe" -ForegroundColor Green
} else {
  Write-Host "  -> Note: NSIS (makensis.exe) not installed on this machine; skipping Setup.exe (win-unpacked + .zip ready; install NSIS via 'winget install NSIS.NSIS' to emit Setup.exe)." -ForegroundColor DarkYellow
}

if (-not $SkipZip) {
  $ZipFile = Join-Path $OutRoot "Kaona-Flow-$Version-windows-x86_64.zip"
  if (Test-Path $ZipFile) { Remove-Item -Force $ZipFile }
  Compress-Archive -Path (Join-Path $UnpackedDir "*") -DestinationPath $ZipFile -CompressionLevel Optimal
  $Artifacts += $ZipFile
  Write-Host "  -> Portable / OTA Archive ready: $ZipFile" -ForegroundColor Green
}

# 6. Emit SHA-256 Checksum Manifest
Write-Host "[6/6] Computing SHA-256 checksums..." -ForegroundColor Yellow
$ShaManifest = Join-Path $OutRoot "Kaona-Flow-$Version.sha256"
$Lines = @()
foreach ($Art in $Artifacts) {
  if (Test-Path $Art) {
    $Hash = (Get-FileHash -Path $Art -Algorithm SHA256).Hash.ToLowerInvariant()
    $Leaf = Split-Path $Art -Leaf
    $SizeMb = [math]::Round((Get-Item $Art).Length / 1MB, 1)
    $Lines += "$Hash  $Leaf"
    Write-Host "  -> $Leaf ($SizeMb MB) | sha256:$($Hash.Substring(0, 16))..." -ForegroundColor Green
  }
}
if ($Lines.Count -gt 0) {
  $Lines | Set-Content -Path $ShaManifest -Encoding UTF8
}

Write-Host "`nDone! Standalone Windows release staged in: $OutRoot" -ForegroundColor Cyan
