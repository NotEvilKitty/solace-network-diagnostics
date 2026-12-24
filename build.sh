#!/usr/bin/env bash
# Builds "Solace Network Diagnostics.exe" from the source in this repo. Needs mono (mcs).
# Linux/macOS: install mono-complete.  Windows: use the mono or Visual Studio C# compiler (csc) with the same options.
set -e
cd "$(dirname "$0")"
mkdir -p out
sed -e 's/@TITLE@/Solace Network Diagnostics/g' -e 's/@SCRIPT@/Solace_Network_Diagnostics.ps1/g' -e 's/@REPORT@/Solace Network Diagnostics Report.txt/g' \
    -e 's/@APPDIR@/Solace-Network-Diagnostics/g' -e 's/@DESC@/Solace Network Diagnostics - read-only connection checks/g' -e 's/1\.1\.1\.0/1.1.0.0/g' \
    src/Launcher.template.cs > out/Launcher.cs
mcs -target:exe -platform:anycpu -win32icon:assets/solace.ico -win32manifest:src/app.manifest \
    -resource:src/Solace_Network_Diagnostics.ps1,Solace_Network_Diagnostics.ps1 -out:"out/Solace Network Diagnostics.exe" out/Launcher.cs
sha256sum "out/Solace Network Diagnostics.exe"
