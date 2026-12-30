# nvim-scp

[![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-green.svg)](https://neovim.io/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![CI](https://github.com/j4rviscmd/nvim-scp/actions/workflows/ci.yml/badge.svg)](https://github.com/j4rviscmd/nvim-scp/actions/workflows/ci.yml)

Upload and download files and directories between Neovim and a remote host over
plain `scp` — no rsync, no third-party servers, no daemons. Key authentication
only. Fzf-lua-driven, fully async (`vim.system`).

Works with any host defined in your `~/.ssh/config`.

## Requirements

- Neovim 0.10+
- [fzf-lua](https://github.com/ibhagwan/fzf-lua) — path browsing; needs the
  [fzf](https://github.com/junegunn/fzf) binary on `PATH` (0.61.0+;
  paste-to-jump relies on fzf's bracketed paste handling)
- [fidget.nvim](https://github.com/j-hui/fidget.nvim) — notifications and
  transfer progress (works with its defaults; configure fidget yourself to
  change where/how it renders)
- OpenSSH `ssh` + `scp` on your PATH (Windows OpenSSH works; local paths are
  converted to `C:/...` forward-slash form automatically). Older clients that
  still use the legacy SCP protocol (OpenSSH < 9) are handled too: remote paths
  are shell-quoted only there, because only that protocol sends them through
  the remote shell.

## Setup

```lua
-- lazy.nvim
{
  "j4rviscmd/nvim-scp",
  version = "*", -- follow the latest tag (omit to track main)
  dependencies = { "ibhagwan/fzf-lua", "j-hui/fidget.nvim" },
  opts = {
    host = "remote-server",    -- REQUIRED: Host name in ~/.ssh/config
    remote_base_path = "~",    -- where remote browsing starts (default "~")
  },
}
```

`host` is validated lazily: you may load the plugin without it, but running any
command without a host shows an error notification.

### Environment variables

Machine-specific values can live in the environment instead of your tracked
config, so dotfiles stay identical on every machine:

| Variable | Option it sets |
|---|---|
| `NVIM_SCP_HOST` | `host` |
| `NVIM_SCP_REMOTE_BASE_PATH` | `remote_base_path` |

A set, non-empty variable overrides the `setup()` value of its option
(environment > `setup()` > defaults); an unset or empty variable leaves the
`setup()` value or the default in place. The variables are read even when
`setup()` is never called, so a shared config can omit `opts`:

```lua
-- lazy.nvim
{
  "j4rviscmd/nvim-scp",
  version = "*", -- follow the latest tag (omit to track main)
  dependencies = { "ibhagwan/fzf-lua", "j-hui/fidget.nvim" },
}
```

```sh
export NVIM_SCP_HOST=raspi                 # Host name in ~/.ssh/config
export NVIM_SCP_REMOTE_BASE_PATH=/home/pi  # optional, default "~"
```

## Commands

| Command | What it does |
|---|---|
| `:ScpUpload` | Pick a local file or directory, pick a remote directory, push |
| `:ScpUploadCurrent` | Pick a remote directory (starts at the last-used one), push the current buffer's file |
| `:ScpDownload` | Pick a remote file or directory, pick a local directory, pull |

### Browsing

Both browsers share the same fzf-lua UI:

- `<CR>` on a directory descends into it
- `./` confirms the current directory as the target (upload the whole dir,
  etc.) — type `./` and hit `<CR>`, or select the `./` row
- `<CR>` on a file picks it (where files are selectable)
- `..` goes to the parent, one level at a time; the filesystem root is the hard
  limit. Remote paths resolve to their absolute form on listing
  (`cd <path> && pwd`), so `..` climbs above `~` too
- Type a path and hit `<CR>` to jump — or paste one (`cmd+v`) and it jumps
  immediately, no `<CR>` needed: absolute (`/...`, `~/...`), or relative
  to the current dir. Path-shaped input always jumps — it never picks a
  filtered entry. A directory opens directly; a file opens its parent with
  the file preselected — press `<CR>` again to confirm it. A path that does
  not exist (or a file where only directories are selectable) errors and
  reopens the picker where it was.
- `<Esc>` cancels

If the target already exists (checked before every transfer), you get an
`Overwrite / Cancel` prompt. Cancelling is silent.

`:ScpUploadCurrent` refuses to run on modified buffers (save first) and on
buffers with no backing file.

## Keymaps (suggested)

```lua
vim.keymap.set("n", "<leader>su", "<cmd>ScpUpload<cr>", { desc = "SCP upload" })
vim.keymap.set("n", "<leader>sc", "<cmd>ScpUploadCurrent<cr>", { desc = "SCP upload current file" })
vim.keymap.set("n", "<leader>sd", "<cmd>ScpDownload<cr>", { desc = "SCP download" })
```

## Behavior notes

- Transfers run async; multiple transfers may run in parallel.
- Transfer state and messages render through fidget: an in-flight transfer is
  a fidget progress item (spinner while `scp` runs), one-shot messages and
  failures (with a stderr tail) are fidget notifications.
- `BatchMode=yes` is always passed, so a dead tunnel fails fast instead of
  hanging on a password prompt.
- Remote listings use `cd <path> && pwd && ls -1F`: the path resolves to its
  absolute form (`~` becomes `/home/...`), which is what `..` navigates on.
  Symlinks are treated as files (not descendable).
- Remote paths may contain spaces and quotes. Every ssh remote command carries
  the path shell-quoted (the remote shell re-splits ssh's argv), while scp's
  remote argument is quoted only for the legacy SCP protocol — the SFTP mode of
  OpenSSH 9+ takes the path verbatim, where quotes would become part of the name.
  The protocol is probed lazily with `ssh -V` and cached for the session.
- The last-used remote dir and local download dir are remembered for the
  session only (in-memory) and used as the starting point of every picker; if a
  remembered remote dir was deleted remotely, browsing falls back to
  `remote_base_path` with a warning. The upload source picker always starts at
  the current working directory.

## Flow

How a transfer flows end to end. All remote/transfer steps are async
(`vim.system`); both browsers share one fzf-lua picker builder — local via
`vim.fs`, remote via `ssh 'cd <path> && pwd && ls -1F'` (absolute-path
resolution for parent navigation).

```mermaid
flowchart TD
    U[":ScpUpload"] --> LP["local source picker<br>(starts at cwd — pick a file,<br/>or `./` to take the whole dir)"]
    UC[":ScpUploadCurrent"] --> B{"buffer backed by a file<br/>and unmodified?"}
    B -- no --> BE["ERROR notify, stop"]
    B -- yes --> RP
    D[":ScpDownload"] --> RP["remote picker<br>(starts at last-used remote dir,<br/>validated with `ssh test -d`,<br/>falls back to remote_base_path)"]
    LP --> TP["remote dir picker<br>(dirs only, same start memory)"]
    RP --> DP["local dir picker<br>(starts at last-used local dir or cwd)"]
    TP --> X{"target exists?<br/>remote: `ssh test -e`<br/>local: libuv fs_stat"}
    DP --> X
    X -- no --> T["scp -o BatchMode=yes -r ...<br>(args as list, via vim.system)"]
    X -- yes --> O{"Overwrite / Cancel"}
    O -- Cancel --> CE["INFO notify, stop"]
    O -- Overwrite --> T
    T -- "exit 0" --> OK["fidget progress handle finishes"]
    T -- "exit != 0" --> FE["fidget ERROR notify + stderr tail"]
```

## Development

No test framework; verification is a manual smoke test against a real host
(the `host` from `setup()` or `$NVIM_SCP_HOST`), on both Windows and macOS:

1. `setup()` without `host` and `NVIM_SCP_HOST` unset → commands error
   gracefully (ERROR notify)
2. `:ScpUpload` file → lands on remote; a fidget progress item appears while
   the transfer runs and finishes on success
3. `:ScpUpload` dir (`./` confirm inside it) → dir lands on remote
4. `:ScpUploadCurrent` twice → second picker opens at the last-used dir
5. `:ScpUploadCurrent` on a modified buffer → ERROR, no transfer
6. `:ScpUploadCurrent` on a non-file buffer (netrw etc.) → ERROR, no transfer
7. `:ScpDownload` file and dir both work
8. Overwrite prompt appears in both directions; Cancel aborts silently
9. Tunnel down → fast `BatchMode` error, no hang
10. `../` and `./` navigation in both browsers; on remote, `~` shows `../`
    (title switches to the absolute home path) and climbs one level at a time
    up to `/`
11. Paths with spaces transfer correctly in all four roles: upload into a
    remote dir with a space in its name, upload a file whose own name has a
    space, download from a remote path with a space, download into a local dir
    with a space; browsing descends into space-named remote dirs and a path
    jump to one works. Repeat once with an OpenSSH < 9 client to cover the
    legacy-quoting branch
12. Windows: `C:\...` converts to `C:/...`, scp succeeds with Windows OpenSSH
13. Path jump in both browsers: relative and absolute dir paths open directly;
    a file path opens its parent with the file preselected (next `<CR>`
    confirms); a missing path errors and reopens the previous dir; a file path
    in a dirs-only picker (upload/download destination) errors gracefully
14. Environment variables: with `NVIM_SCP_HOST` set and no `host` in
    `setup()`, every command works against that host; with
    `NVIM_SCP_REMOTE_BASE_PATH` set, remote browsing starts there (fresh
    session); with both unset, the `setup()` values behave as before; a set
    variable wins over a different `setup()` value

Lua formatting: [stylua](https://github.com/JohnnyMorganz/StyLua)
(`stylua.toml`); formatting runs in CI, no need to run it by hand.

## Roadmap

### Post-MVP

- [x] Project `CLAUDE.md` — dev conventions (branching, commit style, stylua)
- [x] CI — stylua format check + selene lint
- [x] LICENSE (MIT)
- [x] Automated releases (release-please) — merging `feat:`/`fix:` commits to
  main opens a release PR with the `CHANGELOG.md` entry; merging it creates
  the `vX.Y.Z` tag and the GitHub Release
- [ ] Minimal tests — headless path helper checks
- [ ] mkdir from picker — create a new directory inside the destination picker
- [ ] Multi-select batch transfer — fzf-lua tab-selection of several files
- [ ] `scp -C` compression — opt-in via config (`compress = true`)
- [ ] Transfer progress display
- [ ] Persist last-used dirs across sessions
- [ ] Multi-host profiles
- [ ] Auto-upload on save (opt-in)
- [ ] Neo-tree / oil.nvim integration
- [ ] rsync / differential sync
- [ ] Rename on conflict — when the target already exists, offer
  Overwrite / Rename / Cancel (the rename option only appears then)

## License

[MIT](LICENSE)
