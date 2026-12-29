# Plan: AI keymaps, Codex, and Claude account switching

Status: **implemented.** Headless routing and account tests passed. The
Claude IDE switch was tested with a simulated transport and CLI. Live account
connections still need verification.

## Goal

1. Add Codex next to Claude Code.
2. Make the AI keys easy to remember across all tools.
3. Switch between two Claude accounts (`claude` / `claude-personal`) with one key.

---

## Part 1: AI keymaps

Two groups:

- **`<leader>c` = the main two:** Claude and Codex.
- **`<leader>a` = other agents:** OpenCode, Copilot, Command Code, Antigravity.

Claude and Codex actions have fixed destinations. The other agents share
actions and show a chooser when more than one eligible session is available.

### Main group: `<leader>c`

| Key | Action | Works with |
|---|---|---|
| `<leader>cc` | Open/hide **C**laude | Claude |
| `<leader>cx` | Open/hide Code**x** | Codex |
| `<leader>cf` | **F**ocus Claude | Claude |
| `<leader>cs` | **S**end visual selection | Claude |
| `<leader>cb` | Add current file | Claude |
| `<leader>cr` | **R**esume (pick a session) | Claude |
| `<leader>cC` | **C**ontinue the last session | Claude |
| `<leader>ca` / `<leader>cd` | **A**ccept / **d**eny diff | Claude only |
| `<leader>cu` | **U**sage | Claude only |
| `<leader>cp` | Switch account (**p**rofile) | Claude only |
| `<leader>cS` | Draft the visual **S**election | Codex |
| `<leader>cB` | Draft a reference to the current file | Codex |

- `<leader>cF` formats the current file.
- In a file tree, `<leader>cs` adds the selected file to Claude.

### Squad: `<leader>a`

| Key | Tool |
|---|---|
| `<leader>ao` | **O**penCode |
| `<leader>ap` | Co**p**ilot |
| `<leader>am` | Co**m**mand Code |
| `<leader>ag` | Anti**g**ravity (`agy`) |

| Key | Shared action |
|---|---|
| `<leader>aa` | Show/hide, with a tool picker when no session is active |
| `<leader>as` | **S**end selection or current line |
| `<leader>ab` | Send a reference to the current file |
| `<leader>ae` | Send **e**rrors (diagnostics) |
| `<leader>ar` | Draft the **r**esume command. Press Enter in the selected terminal. |
| `<leader>a/` | Pick a ready-made prompt |
| `<leader>ad` | **D**etach/close the session |

Hidden sessions still count as active. Use the eligible session directly when
there is exactly one. With multiple matches, pick a labeled destination before
sending any context. With no active session, context actions prompt for a
supported tool. Detach only applies to a running session. Canceling the picker
leaves the sessions alone. Capture the editor buffer and visual selection
before opening a picker.

Show a short message when an action has no supported destination. For
Antigravity, use its existing file and line references.

### Existing keys that change

| Today | After |
|---|---|
| `<leader>a` harpoon add file | `<leader>m` (**m**ark) |
| `<leader>ac` / `ab` / `as` Antigravity | `<leader>ag`, then the shared actions |
| `<leader>k*` Copilot | `<leader>ap`, then the shared actions |
| `<leader>K*` Command Code | `<leader>am`, then the shared actions |

Unchanged: `<A-k>` / `<A-K>` focus, `<leader>o*` OpenCode extras, `<C-.>`,
and the PR key `<leader>gpa`.

### How Codex is added

Through `sidekick.nvim`, which is already installed and supports Codex, so
there is no new plugin.

- Codex opens in a right split at 120 columns or wider and a bottom split
  below that threshold so opening both panes leaves room to edit.
- Approve Codex edits in its terminal. Sidekick reloads clean buffers when
  it sees a disk change. Neovim reports a conflict for modified buffers.
- Open Codex with `<leader>cx`, then use `/resume` in its terminal. A future
  shortcut for `codex resume --last` must use the same working directory as
  that Codex session.

---

## Part 2: Claude account switching

### How you use it

- `<leader>cp` flips to the other account.
- `:ClaudeAccount` does the same. Use `:ClaudeAccount personal` to pick a
  profile by name.
- The statusline shows the active account: `🤖 personal 5h:12% wk:30%`.
- Neovim remembers the last account after a restart.

### Where you edit it

At the top of `lua/neotredis/claude_account.lua`:

```lua
local accounts = {
  { name = "work",     cmd = "claude",          dir = "~/.claude" },
  { name = "personal", cmd = "claude-personal", dir = "~/.claude-personal" },
}
```

- `name`: the label you see
- `cmd`: the command to run
- `dir`: that account's config folder

A third account is one more line; `<leader>cp` then cycles through them.

### What happens on a switch

1. Resolve and validate the requested profile. If Claude is running, including
   in a hidden pane, ask before closing it. Canceling leaves the session and
   selected profile in place. Prevent overlapping switches.
2. Record the old profile and terminal visibility. Close its CLI and stop the
   editor connection while the lock directory still points to the old profile
   so the plugin removes the right lock file.
3. Set the plugin's cached lock directory and the Claude CLI command and
   environment to the new profile. Restart the editor connection.
4. Persist the profile and refresh usage after the new connection starts.
   Reopen the terminal if it was visible before. If the switch fails, restore
   the old profile and its IDE connection and report the error.

**Chats do not move between accounts.** Each account keeps its own history.
Switch back and press `<leader>cC` to continue the old chat.
Each Neovim instance uses one Claude profile at a time. To keep work and
personal Claude running together, start separate Neovim instances with
`CLAUDE_CONFIG_DIR` set to each profile directory at startup. The explicit
startup profile takes precedence over the saved default for that instance.

### Two problems this avoids

- **Lost editor connection.** The pinned plugin computes its IDE lock
  directory when its lockfile module loads. Restarting its server after only
  changing `CLAUDE_CONFIG_DIR` leaves the cached directory unchanged.
- **Wrong usage numbers.** `claude_usage.lua` reads the active profile and
  keeps each account's usage cache separate. An earlier profile's response
  cannot update the current profile's display.

---

## Files

| File | Change |
|---|---|
| `lua/neotredis/claude_account.lua` | New: account list, switching, saved choice |
| `lua/neotredis/ai.lua` | New: shared actions and destination picker for `<leader>a` |
| `lua/neotredis/claude_usage.lua` | Supply the active profile and its usage to lualine |
| `lua/neotredis/plugins/ai/claude_code.lua` | Use the active account and keep direct Claude actions |
| `lua/neotredis/plugins/ai/sidekick.lua` | Add Codex and replace the `<leader>k*` / `<leader>K*` keys |
| `lua/neotredis/plugins/ai/antigravity.lua` | Move to `<leader>ag` |
| `lua/neotredis/plugins/ai/opencode.lua` | Add `<leader>ao` |
| `lua/neotredis/plugins/harpoon.lua` | Move add-file to `<leader>m` |
| `lua/neotredis/plugins/lualine.lua` | Keep the Claude profile visible across editor and terminal splits |
| `tests/ai_spec.lua`, `tests/claude_account_spec.lua` | Check routing and profile switching |
| `DOCUMENTATION.md`, `PROJECT.md` | Update the key tables |

## Build order

1. Codex on `<leader>cx`, with explicit context keys and a usable split.
2. Claude account switching, including usage and rollback.
3. The `<leader>a` squad and the harpoon move.
4. Docs.

## Checks

- Open Claude and Codex together at wide and narrow widths. Check both sets of
  context keys with either pane focused most recently and after hiding a pane.
- Switch in both directions with Claude visible, hidden, and closed. Check
  cancellation, a failed IDE restart, and profile selection on a fresh start.
- Confirm Claude connects to Neovim on both accounts and the usage display
  stays on the right account after a quick double switch with a request pending.
- Check the shared actions with zero, one, and multiple eligible sessions.
  Check selection and file routing, picker cancellation, and unsupported actions.
- Confirm no key clashes and that Neovim starts without errors.
- Run the existing PR tests.

## Git

- Preserve the existing PR review work while updating the AI key tables.
- Issue creation, commits, and pushes require a separate request.
