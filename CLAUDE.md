# CLAUDE.md

## Language

- Code, comments, docs, commit messages, PR/issue bodies: English
    - `.language` = `english`

## Formatting

- Do not format lua files by hand
    - stylua via `stylua.toml`; CI (`.github/workflows/ci.yml`) enforces
      stylua + selene, no need to run them locally

## Testing & verification

- No test framework. Verification is a manual smoke test against a real host
  (the `host` from `setup()` or `$NVIM_SCP_HOST`)
    - Checklist: README.md "Development"
- The agent cannot verify transfers on its own; a human runs the smoke test

## Releasing

- Automated by release-please (`.github/workflows/release-please.yml`,
  `release-please-config.json`, `.release-please-manifest.json`): merging
  release-triggering commits to main opens a `chore(main): release X.Y.Z` PR
  that adds the `CHANGELOG.md` entry and bumps the manifest; merging it
  creates the `vX.Y.Z` tag and the GitHub Release
- Only `feat:`, `fix:`, `perf:`, `revert:` and breaking changes (`!` or a
  `BREAKING CHANGE:` footer) trigger a release. Changes with no user impact
  (dev-only code, CI, tooling, docs) must use `docs:`, `chore:`, `ci:`,
  `test:`, `style:`, `refactor:` or `build:` so no pointless version is cut
- Pre-1.0, a breaking change bumps the minor version
  (`bump-minor-pre-major`)
- The release PR is opened with the default `GITHUB_TOKEN`, so CI never runs
  on it and the required `stylua`/`selene` checks never report, and the
  `require-ci-on-main` ruleset has no bypass — report the checks by running
  the workflow on its branch, then merge normally:
  `gh workflow run ci.yml --ref release-please--branches--main`, wait for it,
  then `gh pr merge <n> --merge`
- Never tag, bump the manifest or write `CHANGELOG.md` entries by hand, and
  do not use the global `release` skill in this repo

## Implementation constraints

- `fzf-lua` (pickers; requires the `fzf` binary on PATH) and `fidget.nvim`
  (notifications + transfer progress) are the only dependencies — do not add
  new ones
- Run external commands (`ssh`/`scp`) async via `vim.system`, args as a list
  (no local shell). Remote paths are still re-split by the remote shell, so
  quote them with `quote_remote` in `transfer.lua`
- Windows is first-class: gate local path conversion on `vim.fn.has("win32")`
- Transfer flow: README.md "Flow"; future work: README.md "Roadmap"
