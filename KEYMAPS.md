# Neovim Keymaps & Workflows

Leader key: `Space`. `Mod` below = Super (niri). Terminal cycling uses `<C-j>/<C-k>`, so split nav uses `<C-h>/<C-l>` (left/right) and `<C-w>j/k` (down/up).

## 🔑 General
| Key | Action |
|-----|--------|
| `<leader><leader>` | Smart Find — `git_files` (in repo) or `find_files` |
| `<leader>c` | Clear search highlighting |
| `<leader>s` | Save buffer |
| `<leader>q` | Save all + quit |
| `<leader>Q` | Save session + return to dashboard |
| `<leader>R` | Reload current config file |
| `<leader>lf` | LSP format buffer |
| `<leader>mm` | Make build |
| `n` / `N` | Next/Prev search match (centered) |
| `<C-Tab>` | Switch to last buffer |

## 🖥️ Terminal (termd PTY supervisor — no multiplexer UI)
| Key | Action |
|-----|--------|
| `<C-t>` | Strict toggle of the LAST-ACTIVE terminal (hide/show; the process stays alive) |
| `<C-j>` / `<C-k>` | Cycle terminals: **C-j = previous, C-k = next**, always staying in normal mode (terminal mode keeps C-j/C-k for the shell) |
| `<C-n>` | New terminal instance (normal mode; in terminal mode C-n stays with the shell) |
| `<C-d>` | Kill current terminal (normal mode). In terminal mode C-d stays the shell EOF; C-t then C-d to delete |
| `<C-f>` / `<C-b>` | Inside a terminal buffer (normal mode): native page scroll; j/k work too |
| `<C-Esc>` (term mode) | Exit terminal mode — normal mode then gives you hjkl, w/b, gg/G, search (/), and visual select/yank (v/y) |
| `<leader>st` / `:Settings` | **Settings TUI** — categories for Terminal (popup style: floating/fullscreen/bottom/right/left, size, border, transparency, scrollback), Editor, Appearance (theme), LSP idle. Changes apply + persist immediately |
| `<leader>th` / `:TerminalHistory` | Full session history as searchable text buffer (daemon raw log, ANSI-stripped; search/yank beyond the terminal buffer) |
| `<leader>tz` | Open the project's PRIMARY terminal (strict toggle, never cycles) |
| `<leader>tn` | New terminal instance |
| `<leader>ts` | Switch terminal (telescope) |
| `<leader>tt` | TUI registry (singleton per command — one lazygit per project, forever) |
| `<leader>jX` | lazygit / lazydocker / btop / yazi / glow etc. — singletons |
| `:TerminalDebug` | Dump registry (session/alive/attached/open) to /tmp/nvim-term-debug.txt |

Process ownership lives in **termd** (a minimal C++ PTY supervisor, not tmux). The
float is a raw attach client: the terminal buffer receives the original byte
stream, so colors are preserved and normal mode/visual mode behave natively — no
status bar or screen emulation is layered on top. Hiding or quitting Neovim
detaches the client but the process keeps running; reattaching replays the raw
ANSI scrollback. After a **machine reboot**, `termd restore` recreates the session
and re-runs the captured foreground command (btop/lazygit/pi/...), then returns to
a shell when it exits.

Backend commands: `termd list|attach|create|kill|restore|snapshot`.
State/logs: `$XDG_STATE_HOME/termd` (raw per-session logs, colors intact).

## 🧲 Workspaces (terminal groups + project linking)
| Key | Action |
|-----|--------|
| `<leader>tw` | Workspace switcher (one float shows the group's active terminal; dots + C-j/k cycle members) |
| `<leader>tN` | New named workspace |
| `<leader>tW` | **New terminal in the active workspace** (shell) |
| `<leader>tC` | **New terminal in the active workspace** (prompt for command) |
| `<leader>tK` | Kill workspace (every member process + journal entry) |
| `<leader>tL` | **Link** the selected workspace to the current project directory |
| `<leader>tU` | Unlink a workspace |
| `<leader>tO` | Open the workspace linked to the current cwd |
| `:TerminalDebug` | Dump terminal registry (id/gen/alive/pid/last exit/cmd/recipe) to /tmp/nvim-term-debug.txt |

Workspaces are editor-side groups of daemon-owned sessions. Linking stores the project directory
in the journal so returning to that project can reopen its workspace with
`<leader>tO` (and the link is shown in the workspace picker).

## 🧠 LSP
| Key | Action |
|-----|--------|
| `gd` / `gD` | Definition / Declaration |
| `gr` / `gi` | References / Implementation |
| `K` | Hover docs |
| `<C-k>` (insert) | Signature help |
| `<leader>rn` | Rename |
| `<leader>ca` | Code action |
| `<leader>e` | Show diagnostics float |
| `[d` / `]d` | Prev/Next diagnostic |
| `[e` / `]e` | Prev/Next **error** |
| `<leader>dd` | Trouble: diagnostics list |
| `<leader>lh` | Toggle inlay hints |
| `<leader>ls` / `<leader>lw` | Document / workspace symbols (telescope) |
| `<leader>cS` | C/C++: switch source/header (clangd) |
| `<leader>cD` / `gy` | Type definition |
| `<leader>cl` | C/C++: line diagnostics |
| `<leader>lf` | Format buffer (conform, LSP fallback) |

clangd runs with `--background-index` but **without `--clang-tidy`** by default
(the per-file lint was the input-lag source). Compile databases are discovered in
the project root and common build dirs (build/out/builddir/cmake-build-*).

| Command | Action |
|---------|--------|
| `:CppInfo` | clangd root, compile DB, tidy state |
| `:ClangdRestart` | Restart clangd for the current buffer |
| `:CppTidyToggle` | Enable/disable `--clang-tidy` for new clangd clients |
| `:CppGenCompileDb` | `cmake -DCMAKE_EXPORT_COMPILE_COMMANDS=ON` into ./build |

## 🔍 Telescope
| Key | Action |
|-----|--------|
| `<leader>ff` | Find files (all) |
| `<leader>i` / `<leader>gf` | Git files |
| `<leader>r` | Resume last picker |
| `<leader>/` | Live grep |
| `<leader>fw` | Grep word under cursor |
| `<leader>fr` | Frecency (recent files) |
| `<leader>fu` | Undo tree |
| `<leader>fh` / `fk` / `fc` / `fm` | Help / keymaps / commands / marks |
| `<leader>fo` | Old files |
| `<leader>b` | Buffers |
| `<leader>gc` / `gb` / `gs` | Git commits / branches / status |

## 💾 Session
| Key | Action |
|-----|--------|
| `<leader>ss` | Search sessions |
| `<leader>sr` | Restore session for cwd |
| `<leader>sS` | Save session |
| `<leader>sd` | Delete session |

## 📁 Files / Dirs
| Key | Action |
|-----|--------|
| `<leader><tab>` | File Manager — floating NeoTree (primary) |
| `<leader>n` | NeoTree sidebar reveal |
| `yy` (in neo-tree/netrw) | Yank full path |

**NeoTree (in-tree) bindings:**
| Key | Action |
|-----|--------|
| `L` | Create symlink → cursor node |
| `<C-j>` / `<C-k>` | Cycle sources (files → buffers → git_status) |
| `V` + `x` / `d` / `y` | Multi-select: cut / delete / copy all selected |
| `<` / `>` | Prev / next source (same as `<C-k>` / `<C-j>`) |
| click winbar tabs | Flip sources (files / buffers / git_status) |

## 🧱 Text Objects (treesitter)
| Key | Action |
|-----|--------|
| `af` / `if` | Around / inner function |
| `ac` / `ic` | Around / inner class |
| `aa` / `ia` | Around / inner parameter |
| `]]` / `[[` | Next / prev class (move) |
| `]m` / `[m` | Next / prev function (move) |
| `<CR>` / `<Tab>` | Incremental selection |

## 📋 Yank / Path
| Key | Action |
|-----|--------|
| `<leader>yp` | Yank full path |
| `<leader>yr` | Yank relative path |
| `<leader>yn` | Yank filename |

## 🔧 Misc
| Key | Action |
|-----|--------|
| `<leader>vm` | Vim motions registry |
| `<leader>fm` | Open RSS reader |
| `<leader>fs` | Search RSS feeds |
| `]t` / `[t` | Next / prev TODO comment |
| `<leader>gg` | LazyGit (floating) |
| `<leader>a` | Toggle Aerial outline |

## 🪟 Window / Split
| Key | Action |
|-----|--------|
| `<leader>-` / `<leader>=` | Split horizontal / vertical |
| `<C-h>` / `<C-l>` | Move left / right split |
| `<C-w>j` / `<C-w>k` | Move down / up split |
| `<C-arrows>` | Resize splits |
| `<leader>t` / `tc` / `to` | New / close / only tab |

## 🖥️ WM (niri) — quick reference
| Key | Action |
|-----|--------|
| `Mod+D` | Noctalia launcher |
| `Mod+Shift+R` | Restore saved session |
| `Mod+B` | Open btop |
| `Mod+V` | Clipboard history picker |
| `Mod+Shift+M` | Move window to workspace |
| `Mod+Z` | Zen (hide bar) |
| `Ctrl+Print` | Save region screenshot to disk |
| `Print` / `Shift+Print` / `Alt+Print` | Region / full / monitor → clipboard |

## Reboot / crash durability
- Journal, scrollback, and the **foreground command** of every terminal are
  snapshotted every 5s (`persist_ms`). A hard shutdown (no `VimLeavePre`) loses
  at most that window.
- Restore is eager: every recorded instance is a live terminal immediately
  (hidden), then the last-active is shown. `C-j`/`C-k` switch between live
  instances, never spawning mid-navigation.
- TUIs launched *inside* a shell are captured from the terminal's foreground
  process group and re-launched on restore (then return to an interactive shell
  when they exit). Shell-only instances replay their scrollback above a fresh
  shell.
- `C-t` hides only when the float is the focused window; if focus moved to
  another window it raises the float instead.
