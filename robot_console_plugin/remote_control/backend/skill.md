---
name: remote-control
description: Run commands on, inspect, fix, and copy files to or from the user's other Windows computers (the devices in the remote-control lobby, e.g. a laptop or a family member's PC). Use when the user asks to do anything on another computer.
---

# Control Another Computer (remote-control)

Executable: `{exe}` (written below as `remote-control`). It connects to devices in this computer's remote-control lobby using the same permissions as screen control.

## List Available Devices First

```
remote-control devices
```

Each line shows: name, status (`online` / `offline` …), and device ID. Pass either the device name (case-insensitive; any unique partial match works) or the device ID as `<device>`.

## Run Commands

```
remote-control exec <device> '<PowerShell command>'
remote-control exec <device> --cwd 'D:\proj' 'git status'
```

- Commands run in the remote PowerShell (`pwsh` if PowerShell 7 is installed, else Windows PowerShell 5.1) with UTF-8 output; `stdout` and `stderr` are returned separately.
- The exit code matches the remote command's exit code; `255` indicates a local or connection failure (unreachable, refused, powered off), with the reason written to `stderr`.
- Each `exec` spawns a fresh PowerShell process—variables and the current directory do not persist across calls. Use `--cwd` or `Set-Location` inside the command to work in a specific folder. Default directory is the remote user's home folder.
- Non-interactive (no terminal): never run programs that wait for interactive input (they will hang). Pass `-y`, `-Force`, `-NonInteractive`, etc., or pipe input via stdin: `Get-Content in.txt | remote-control exec <device> '$input | ...'`.
- Wrap the command in single quotes in bash (to prevent `$` expansion) and in PowerShell as well.
- On the first connection to a trusted device, a prompt appears on the remote screen asking the user to allow control (waits up to 30 seconds; a notice is printed to `stderr`). Subsequent commands within 60 seconds do not prompt again. Devices marked as "My PC" run immediately without prompting. If the remote computer has the background service installed, commands run as Administrator.
- A banner at the top of the remote screen shows that this computer is controlling it, and the remote user can disconnect at any time.

## Copy Files

```
remote-control cp .\report.pdf <device>:Desktop
remote-control cp '<device>:D:\logs' .\logs
```

Specify the remote side as `device:path`. Relative remote paths start from the remote user's home folder. If the destination is an existing folder, files are copied into it; otherwise the destination takes that name. Folders are copied recursively, and existing files with the same name are overwritten.

## Best Practices

- Before modifying the remote system, run read-only commands to inspect the current state and tell the user what you plan to do.
- Ask the user for confirmation before hard-to-reverse actions such as deleting files, rebooting, or changing network/proxy settings.
- When the user wants an interactive session themselves, let them know they can click **Terminal** in the device's `⋯` menu in the lobby or in the viewer window's title bar.
