# zsh startup

Plugins live under `~/.local/share/zsh/plugins` (cloned by `init.sh`, outside
this repo) and load without oh-my-zsh. Core shell options, completion setup, and
migrated aliases/helpers live in `zsh/.config/zsh/shell-defaults.zsh`;
interactive typing/completion plugins (`compinit`, `ssh-agent`, `fzf-tab`,
`zsh-autosuggestions`, `zsh-autopair`, `fast-syntax-highlighting`) are deferred
until the first prompt is on screen via `zsh-defer`. In Herdr, zsh initializes the SSH
agent before the first prompt so pane commands inherit the shared socket.

A warm `zsh -i -c exit` takes ~22ms, and an interactive PTY shows the first
prompt in ~45ms. Measure either side of a change: the `zprof` lines sit
commented at the top of `zsh/.zshrc`, and wall clock comes from
`for i in {1..5}; do /usr/bin/time zsh -i -c exit; done`. zprof accounts only
for functions, so time the top-level `eval "$(tool init …)"` subprocesses
separately; they are invisible to it. Machine load skews these numbers, so check
`uptime` before believing a slow result.

Starship renders only the left prompt. `zsh/.config/zsh/rprompt-async.zsh`
renders `RPROMPT` asynchronously via `zle -F` (computing `git_master_status` in
a background subshell and using native `%D{%H:%M:%S}` for time), so Starship
runs once per prompt and never blocks on git status scripts.

Plugin load order determines key ownership: `fzf --zsh` binds TAB, so
`_load_deferred_plugins` runs `enable-fzf-tab` after `compinit`, loads
`fast-syntax-highlighting` last, and re-sources `key-bindings.zsh` at the end.
After changing plugin order, confirm in an interactive shell (once `zsh-defer`
has flushed) that `^I` is `fzf-tab-complete`, `^R` is `_atuin_search_widget`,
`^T` is `fzf-file-widget`, and `^[c` is `fzf-cd-widget`.

Two slowdowns are expected rather than regressions. Deleting `$ZSH_COMPDUMP` or
letting it age past 24h triggers a full `compinit` rebuild on the next shell. A
shell that cannot write `~/.cache/zsh` falls back to running each init command
for real. Init output is cached there and keyed on the binary's (and script's)
mtime; run `evalcache-clear` if a tool behaves like an older version.
