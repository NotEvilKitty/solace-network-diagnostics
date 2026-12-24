# Solace Network Diagnostics

Read-only network checks that help find the cause of lag, timeouts and connection problems on the Solace / Project SMP network.

Made by **NotEvilKitty** for **Solace** — [solaceclient.com](https://solaceclient.com). Version **1.1.0**. Works on Windows 10 and 11.

## Is it safe?

All the code is here, so you can read it. The `.exe` is only a small launcher (`src/Launcher.cs`). It has the PowerShell script `src/Solace_Network_Diagnostics.ps1` packed inside. On start it saves that script to `%LOCALAPPDATA%\Solace-Network-Diagnostics\app\` and runs it with Windows PowerShell. That's all it does.

- It is read-only: it changes nothing on your PC or network.
- It does not collect passwords, browser history, cookies, saved logins or personal files.
- Nothing is uploaded. One report file is saved on your Desktop, and you choose who to send it to.

## Check it yourself

1. **Read the script:** `src/Solace_Network_Diagnostics.ps1` is plain text. Everything the tool does is in that file.
2. **Compare with what ran:** after running the exe, open `%LOCALAPPDATA%\Solace-Network-Diagnostics\app\`. The script there is the same as `src/Solace_Network_Diagnostics.ps1` in this repo.
3. **Build it yourself:** install the [.NET SDK](https://dotnet.microsoft.com/download) and run `dotnet build -c Release` in this folder. Official releases are built the same way by GitHub Actions (`.github/workflows/release.yml`), never on a personal PC.
4. **Check the release file:** each release lists the SHA256 of its exe. Compare it with `Get-FileHash ".\Solace Network Diagnostics.exe"` in PowerShell, or upload the file to [virustotal.com](https://www.virustotal.com).

Until the exe is code-signed, Windows SmartScreen may warn you. Click **More info → Run anyway** only if you got the file from this repo's Releases page.

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org) (once approved). Team roles, privacy policy and how to check a signature: [Code signing policy](CODE_SIGNING_POLICY.md).

## Docs

- [How to run](docs/HOW%20TO%20RUN.txt)
- [What it does, step by step](docs/WHAT%20IT%20DOES.txt)

## License

MIT, see [LICENSE](LICENSE).
