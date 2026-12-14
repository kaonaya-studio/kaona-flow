@echo off
SETLOCAL
SET "ELECTRON_RUN_AS_NODE="
SET "ANTIGRAVITY_AGENT="
SET "PATH=C:\Program Files\nodejs;%PATH%"
cd /d "%~dp0apps\desktop"
if exist ".\node_modules\electron\dist\KaonaSpeech.exe" (
    start "" ".\node_modules\electron\dist\KaonaSpeech.exe" .
) else (
    start "" ".\node_modules\electron\dist\electron.exe" .
)
