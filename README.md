# claude-desktop-profiles

Run several Claude Desktop accounts side by side on Windows (say, personal and work), each in its own window with its own sign-in, settings, connectors and local data. A small link router makes sure sign-in and connector links come back to the window that asked for them.

> Unofficial community tool. Not made by or affiliated with Anthropic.

## The problem

Claude Desktop is an Electron app, so you can start a second, fully separate instance by giving it its own data folder:

```powershell
& "$env:LOCALAPPDATA\Microsoft\WindowsApps\claude-desktop.exe" --user-data-dir="$env:USERPROFILE\ClaudeProfiles\Work"
```

That part works. What breaks is every `claude://` link: SSO sign-in callbacks, connector sign-ins, "open in app" links. Windows sends all of them to the default instance, so an SSO sign-in started in the Work window finishes in the personal one (which ignores it), and the Work window never signs in.

## What this does

- Creates a data folder and a desktop shortcut per extra profile (`Claude (Work)`), plus a shortcut for the default one (`Claude (Personal)`). The default instance keeps its existing data; nothing is moved.
- Registers **Claude Link Router**, an app Windows can use for `claude://` links. It opens each link in the instance it belongs to:
  1. If only the default instance is running, links go there, as before.
  2. SSO sign-in links (`claude://claude.ai/sso-callback`) go to the profile marked for SSO sign-in.
  3. Links whose path names a chat or session go to the one running instance that has that id in its local storage.
  4. Anything else, such as a connector sign-in coming back, goes to the Claude window you used last: you clicked "Connect" there, then the browser took over.
- Refuses links that aren't well-formed `claude://` links (quotes, spaces, backslashes, control characters).
- If anything goes wrong while routing, opens the link in the default instance instead of dropping it.
- Logs each decision (instance, rule, link path; never the query, which can hold a one-time sign-in code) to `ClaudeProfiles\router\router.log`, keeping one older file (`router.log.1`) once it reaches 1 MB.

## Requirements

- Windows 10 or 11 with Claude Desktop installed (the Microsoft Store / MSIX build, which provides the `claude-desktop.exe` launcher; the older per-user installer is detected but untested).
- Windows PowerShell 5.1 (built in).

## Install

From a normal PowerShell window. Not from a shell running inside Claude itself: Windows keeps registry changes made there private to the app, so the installer refuses to run there.

```powershell
git clone https://github.com/AlAswaad99/claude-desktop-profiles.git
cd claude-desktop-profiles
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Name Work -SsoProfile Work
```

| Parameter | Meaning |
|---|---|
| `-Name` | Extra profiles to add, e.g. `-Name Work, Client`. Letters, digits, space, `_`, `-` and `.`; not `default`, `router`, Windows device names (`CON`, `NUL`...) or the default's label, and no leading or trailing space or dot. |
| `-SsoProfile` | Profiles that sign in with SSO; their sign-in callbacks are routed to them. |
| `-NoSsoProfile` | Profiles that no longer sign in with SSO. |
| `-RemoveProfile` | Profiles to forget: removes them from the router and their desktop shortcut, keeps their data folder. |
| `-DefaultName` | Label for the default instance's shortcut (default `Personal`). |
| `-Root` | Where profiles live (default `%USERPROFILE%\ClaudeProfiles`). |
| `-NoShortcuts` | Skip the desktop shortcuts. |

Running it again changes only what you pass and keeps the rest. Run it with no parameters to update the installed router after pulling a new version.

**Last step, which Windows reserves for you:** the installer opens Settings on Claude Link Router (unless it is already the default). Set it as the default for **CLAUDE** links (or *Settings > Apps > Default apps > Choose defaults by link type > CLAUDE*). Until you do, Windows keeps sending every link to the default instance.

Then open `Claude (Work)` and sign in. If the browser asks to open Claude, allow it.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveShortcuts
```

This removes the router and its registration. Windows keeps the router saved as your choice for CLAUDE links, so if it was the default the uninstaller opens Default apps: choose Claude for CLAUDE links there. If Windows later asks which app should open a `claude://` link, pick Claude. Profile folders and `profiles.json` are kept so you don't lose sign-ins; delete a profile's folder to remove it. `-RemoveShortcuts` also removes the desktop shortcuts and their icons.

## Good to know

- **Last-used rule.** While a connector's browser page is open, don't click into the other Claude window, or its callback goes there.
- **Shared by all instances.** Claude Code's own config (`%USERPROFILE%\.claude`: CLAUDE.md, local skills, plugins) is shared unless you set `CLAUDE_CONFIG_DIR` for a profile. Skills synced from your Claude account are per account.
- **Global shortcuts.** If two instances register the same global hotkey, the first one started gets it.
- **No window should flash** when a link opens: on Windows 10 2004 and later the router runs in a hidden console (`conhost --headless`). On older versions you may see a brief PowerShell flash.
- **Managed PCs.** If your organisation runs PowerShell in Constrained Language Mode, the router can't check which window you used last; links then go to the default instance.

## Troubleshooting

- **A link opened in the wrong window.** Look at the last lines of `%USERPROFILE%\ClaudeProfiles\router\router.log`: each line shows the instance chosen and the rule that chose it (`no profile running`, `sso sign-in`, `id stored there`, `last used window`, `fallback`). A line with `error:` means routing failed and the link went to the default instance.
- **Nothing happens when a link opens.** Check that Claude Link Router is still the default for CLAUDE links (*Settings > Apps > Default apps > Choose defaults by link type*), then try the dry run below.
- **See what the router would do** with a link, without opening anything:

  ```powershell
  powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\ClaudeProfiles\router\Route-ClaudeLink.ps1" "claude://claude.ai/new" -DryRun
  ```

## How it works

`--user-data-dir` gives each instance its own Chromium profile, and Electron's single-instance lock lives in that folder, so instances don't hand their windows to each other. The router is a registered URL handler (`HKCU\Software\Classes\ClaudeLinkRouter.URL`, advertised through `RegisteredApplications`) so you can pick it in Default apps. A plain `HKCU\Software\Classes\claude` command isn't enough: Windows prefers the Store app's own registration. For each link it checks the link, lists running Claude Desktop main processes, maps each one's `--user-data-dir` to a profile (the default instance's data folder comes from its child processes), applies the rules above, and relaunches through the Claude launcher with that profile's `--user-data-dir` and `-- <link>`. Claude's single-instance handling then passes the link to the running window.

## Development

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\ClaudeProfiles.Tests.ps1
```

The routing rules live in `Get-LinkTarget` (`src/ClaudeProfiles.psm1`), which takes the running instances and two lookups as parameters so it can be tested without Claude running. The tests also cover name and link checks, command-line parsing, `profiles.json` and the log. CI runs them, checks that every script parses, and runs PSScriptAnalyzer (settings in `PSScriptAnalyzerSettings.psd1`). Changes are listed in `CHANGELOG.md`.

## License

MIT
