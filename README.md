# Solace Network Diagnostics

Read-only network checks that help find the cause of lag, timeouts and connection problems on the Solace / Project SMP network.

Made by **NotEvilKitty** for **Solace** — [solaceclient.com](https://solaceclient.com). Version **1.1.0**. Works on Windows 10 and 11.

## Is it safe?

All the code is here, so you can read it. The `.exe` is only a small launcher (`src/Launcher.template.cs`). It has the PowerShell script `src/Solace_Network_Diagnostics.ps1` packed inside. On start it saves that script to `%LOCALAPPDATA%\Solace-Network-Diagnostics\app\` and runs it with Windows PowerShell. That's all it does.

- It is read-only: it changes nothing on your PC or network.
- It does not collect passwords, browser history, cookies, saved logins or personal files.
- Nothing is uploaded. One report file is saved on your Desktop, and you choose who to send it to.

## Check it yourself

1. **Read the script:** `src/Solace_Network_Diagnostics.ps1` is plain text. Everything the tool does is in that file.
2. **Compare with what ran:** after running the exe, open `%LOCALAPPDATA%\Solace-Network-Diagnostics\app\`. The script there is the same as `src/Solace_Network_Diagnostics.ps1` in this repo.
3. **Build it yourself:** run `./build.sh` (needs mono). It makes the same exe from this source.
4. **Check the release file:** each release lists the SHA256 of its exe. Compare it with `Get-FileHash ".\Solace Network Diagnostics.exe"` in PowerShell, or upload the file to [virustotal.com](https://www.virustotal.com).

The exe is not code-signed (signing costs money), so Windows SmartScreen may warn you. Click **More info → Run anyway** only if you got the file from this repo's Releases page.

## Docs

- [How to run](docs/HOW%20TO%20RUN.txt)
- [What it does, step by step](docs/WHAT%20IT%20DOES.txt)

## License

MIT, see [LICENSE](LICENSE).
