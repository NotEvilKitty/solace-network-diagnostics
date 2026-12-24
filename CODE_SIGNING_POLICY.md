# Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

## What gets signed

Only `Solace Network Diagnostics.exe`, built from the source in this repository by GitHub Actions (`.github/workflows/release.yml`) on GitHub-hosted runners. Nothing built on a personal PC is signed. Every signing request is approved by hand.

## Team roles

| Role | Members |
|---|---|
| Authors (committers) | [NotEvilKitty](https://github.com/NotEvilKitty) |
| Reviewers | [NotEvilKitty](https://github.com/NotEvilKitty) |
| Approvers | [NotEvilKitty](https://github.com/NotEvilKitty) |

Changes from people outside the team are only merged after review. All team members use multi-factor authentication on GitHub and SignPath.

## Privacy policy

This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it. It sends ping, traceroute, DNS and Minecraft status requests to the Solace / Project SMP server and to public test addresses (1.1.1.1, 8.8.8.8) to measure your connection. Two optional steps ask first and can be skipped: (1) online lookups of your public IP, ISP and rough location using [ipinfo.io](https://ipinfo.io/privacy-policy) and [ipify.org](https://www.ipify.org); (2) a load test that downloads about 25 MB from [Cloudflare](https://www.cloudflare.com/privacypolicy/) (speed.cloudflare.com). Nothing is uploaded: the report is saved only on your Desktop, and you choose who to send it to.

## Changes to your system

None. Solace Network Diagnostics is read-only and changes no settings.

## Uninstall

There is nothing to install. To remove it, delete the exe, the report on your Desktop, and the folder `%LOCALAPPDATA%\Solace-Network-Diagnostics`.

## Check a signed file

In PowerShell: `Get-AuthenticodeSignature ".\Solace Network Diagnostics.exe" | Format-List Status, SignerCertificate`. The signer must be **SignPath Foundation**.
