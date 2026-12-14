# Changelog

## Unreleased

### Fixed
- Profile names that could point outside the profiles folder or clash with the tool are refused: `.`, `..`, `router`, Windows device names, names with a leading or trailing space or dot, and the default instance's label. `-DefaultName` is checked too. Before, `-Name router` shared the router's folder, and uninstalling deleted that profile's data.
- The router no longer drops a link when something fails (for example a hand-edited `profiles.json` or Constrained Language Mode): it logs the error and opens the link in the default instance.
- `profiles.json` with missing fields is read with defaults instead of failing; invalid profile names in it are skipped with a warning.
- The test script now counts a test that throws as a failure, instead of skipping it and reporting success.
- Only the link's path is searched for a chat or session id, so an id in the query (such as an organisation id) no longer decides the instance.
- The default instance's data folder is taken from its running processes, so old data folders no longer make an id look stored in two places.

### Security
- Links are checked before they reach Claude: only well-formed `claude://` links without quotes, whitespace, backslashes or control characters are passed on.

### Added
- `-RemoveProfile` and `-NoSsoProfile` in `install.ps1`. `-Name` is optional, so running `install.ps1` with no parameters updates the installed router.
- The installer and uninstaller refuse to run from a shell inside Claude Desktop, where registry changes stay private to the app.
- The uninstaller opens Default apps when the router was the default for CLAUDE links, and `-RemoveShortcuts` also removes the shortcut icons.
- `router.log` rotates at 1 MB, keeping one older file.
- README troubleshooting section; PSScriptAnalyzer in CI.

### Changed
- Links open without a console flash on Windows 10 2004 and later (`conhost --headless`).
- The window helper is compiled once at install instead of for every link.
- CI runs on pushes to `main` and on pull requests, instead of twice for pull request branches.

## 0.1.0

- First version: extra Claude Desktop profiles with their own shortcuts, and the claude:// link router.
