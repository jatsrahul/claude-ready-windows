# Claude Ready Windows

One command that tells you whether a Windows laptop is ready for **Claude Cowork**, **Claude Code** and the **Windows-MCP** connector, and a second one that fixes whatever is missing.

> Unofficial community tool. Not made by, endorsed by or affiliated with Anthropic or the Windows-MCP project.

## Quick start

Press the **Windows key**, type `PowerShell`, open **Windows PowerShell**, paste one line, press **Enter**.

**Check only** (read-only, changes nothing):

```powershell
irm https://raw.githubusercontent.com/jatsrahul/claude-ready-windows/main/install.ps1 | iex
```

**Check and fix** (installs what is missing, upgrades the rest):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/jatsrahul/claude-ready-windows/main/install.ps1))) -Fix
```

Neither line needs Git. They download this repo to `%USERPROFILE%\claude-ready-windows` and run it.

### Already have Git?

```powershell
git clone https://github.com/jatsrahul/claude-ready-windows.git
cd claude-ready-windows
.\check.cmd
.\fix.cmd
```

You can also double-click `check.cmd` or `fix.cmd` in File Explorer.

## What it checks

| Area | Check | What `-Fix` does |
|---|---|---|
| Windows | 64-bit Windows 10 (1809+) or 11 | reports only |
| Windows | PowerShell 5.1 or newer | reports only |
| Windows | Display language is English (Windows-MCP works best in English) | reports only |
| Windows | github.com, astral.sh, pypi.org, files.pythonhosted.org and claude.ai are reachable | reports only |
| Windows | winget is available | reports only |
| Tools | Git for Windows | installs or upgrades with winget |
| Tools | Node.js 18 or newer | installs or upgrades the LTS with winget |
| Tools | Python 3 (a real one, not the Microsoft Store shortcut) | installs with winget |
| Tools | uv | installs from astral.sh, or updates it |
| Windows-MCP | `windows-mcp` is installed | `uv tool install windows-mcp`, or upgrades it |
| Windows-MCP | It really starts: a live MCP handshake over stdio | reinstalls once and retries |
| Claude | Claude desktop app (where Cowork lives) | installs with winget if it can |
| Claude | `claude_desktop_config.json` has a working Windows-MCP entry | adds it, after a timestamped backup |
| Claude | No second copy of Windows-MCP installed as an extension | reports only |
| Claude | Claude Code | installs with the official installer, or updates it |
| Claude | `%USERPROFILE%\.local\bin` is on PATH | adds it to your user PATH |

Each line ends as `PASS`, `WARN` or `FAIL`. The last line is `RESULT: READY` or `RESULT: NOT READY`, and the exit code is `0` or `1`.

## Details worth knowing

- **Microsoft Store Claude.** The Store version keeps its config in a different folder and does not see your PATH. The script finds that folder and writes the full path to `windows-mcp.exe`, which is what makes Windows-MCP start there.
- **Your config is safe.** Before any change, the existing file is copied to `claude_desktop_config.json.bak-<date>-<time>`. Other MCP servers in the file are kept. The file is saved as UTF-8 without a BOM.
- **Claude not installed yet?** Run `-Fix` anyway. The Windows-MCP entry is prepared, so it works the first time Claude opens.
- **Administrator.** Not needed. Git and Node.js installers may show one Windows permission prompt each; everything else installs for your user only.
- **After a fix.** Fully quit Claude (right-click its icon near the clock, then Quit) and open it again. The first start can take up to a minute.
- **Safe to re-run.** Run it as often as you like.

## Options

```powershell
powershell -ExecutionPolicy Bypass -File .\ClaudeReady.ps1 [-Fix] [-NoUpgrade] [-SkipDesktop] [-NoPause]
```

| Option | Meaning |
|---|---|
| `-Fix` | Install what is missing and upgrade what is there |
| `-NoUpgrade` | With `-Fix`: install missing items only |
| `-SkipDesktop` | Do not require the Claude desktop app (servers, CI) |
| `-NoPause` | Do not wait for Enter at the end |

## If something still fails

| You see | Do this |
|---|---|
| `Internet access` warning | A firewall or company policy blocks the listed sites. Try another network or ask IT to allow them. |
| `winget` not found | Install **App Installer** from the Microsoft Store, then run `-Fix` again. |
| `Windows-MCP starts and answers` fails | Run `-Fix` again. If it still fails, read `%USERPROFILE%\.windows-mcp\server.error.log`. |
| Tools missing in Claude after `READY` | Fully quit Claude from the tray and reopen it. In Settings > Extensions, switch off any Windows-MCP extension so two copies do not clash. |
| `Access is denied` or `blocked by group policy` | Company security software is blocking the install. Ask IT; do not work around it. |

## How it is tested

Every change runs on GitHub's Windows machines: the script is parsed, run in check mode, run with `-Fix`, and then must report `READY` with a live Windows-MCP handshake. See the Actions tab.

## License

MIT
