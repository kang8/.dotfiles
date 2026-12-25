. $ZDOTDIR/env.zsh

# Completions search path
[[ -d $ZSH_PLUGINS_DIR/zsh-completions/src ]] && fpath+=$ZSH_PLUGINS_DIR/zsh-completions/src
[[ -d $HOME/.local/share/zsh/site-functions ]] && fpath+=$HOME/.local/share/zsh/site-functions

. $ZDOTDIR/shell-defaults.zsh

# Starship left prompt (cached init + cached continuation prompt)
() {
  local bin=${commands[starship]:-}
  [[ -x $bin ]] || return 0
  local p2_cache=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/starship-prompt2
  local cfg=${STARSHIP_CONFIG:-$HOME/.config/starship.toml}
  if [[ ! -s $p2_cache || $bin -nt $p2_cache || ( -f $cfg && $cfg -nt $p2_cache ) ]]; then
    [[ -d ${p2_cache:h} ]] || command mkdir -p ${p2_cache:h} 2>/dev/null
    "$bin" prompt --continuation >| $p2_cache 2>/dev/null
  fi
  if [[ -s $p2_cache ]]; then
    local cached_p2=$(<$p2_cache)
    eval "function $bin {
      if [[ \$1 == prompt && \$2 == --continuation ]]; then
        print -rn -- \${(q-)cached_p2}
        return 0
      fi
      command $bin \"\$@\"
    }"
    _evalcache starship init zsh
    PROMPT2=$cached_p2
    unfunction $bin 2>/dev/null
  else
    _evalcache starship init zsh
  fi
}

# Async right prompt (git_master_status + native time), replacing starship right_format
. $ZDOTDIR/rprompt-async.zsh

. $ZDOTDIR/gpg-agent.zsh
. $ZDOTDIR/vim-mode.zsh
. $ZDOTDIR/vim-switch.zsh
. $ZDOTDIR/widgets.zsh
. $ZDOTDIR/alias.zsh

# Tool integrations needed synchronously (all cached via _evalcache, <1ms each)
_evalcache fzf --zsh
_evalcache direnv hook zsh

# atuin setup (UUIDv7 in pure zsh so init never forks `atuin uuid`)
export ATUIN_NOBIND="true"
if [[ -z "${ATUIN_SESSION:-}" || "${ATUIN_SHLVL:-}" != "$SHLVL" ]]; then
  zmodload zsh/datetime 2>/dev/null
  () {
    local -i ms=$(( epochtime[1] * 1000 + epochtime[2] / 1000000 ))
    local ts r1 r2 r3
    printf -v ts '%012x' $ms
    printf -v r1 '%03x' $(( RANDOM & 0xfff ))
    printf -v r2 '%x%03x' $(( 8 | (RANDOM & 3) )) $(( RANDOM & 0xfff ))
    printf -v r3 '%04x%04x%04x' $(( RANDOM & 0xffff )) $(( RANDOM & 0xffff )) $(( RANDOM & 0xffff ))
    export ATUIN_SESSION="${ts}7${r1}${r2}${r3}"
    export ATUIN_SHLVL=$SHLVL
  }
fi
_evalcache atuin init zsh

# navi setup
_evalcache navi widget zsh

# wt https://github.com/max-sixty/worktrunk
_evalcache wt config shell init zsh

# z.lua setup (cached lua init)
if [[ -r $ZSH_PLUGINS_DIR/z.lua/z.lua ]] && (( $+commands[lua] )); then
  export _ZL_FZF_FLAG=${_ZL_FZF_FLAG:-"-e"}
  _evalcache lua $ZSH_PLUGINS_DIR/z.lua/z.lua --init zsh once enhanced fzf
  alias zz='z -i'
  alias zc='z -c'
  alias zf='z -I'
  alias zb='z -b'
  alias zbi='z -b -i'
  alias zbf='z -b -I'
  alias zh='z -I -t .'
  alias zzc='zz -c'
fi

# https://github.com/hchbaw/zce.zsh
. $ZDOTDIR/zce.zsh
zstyle ':zce:*' search-case smartcase

. $ZDOTDIR/key-bindings.zsh
. $ZDOTDIR/local-zshrc.zsh

# Herdr can launch a command before deferred plugins run.
[[ $HERDR_ENV == 1 ]] && _init_ssh_agent

# ---- Deferred interactive plugins (loaded after first prompt via zsh-defer) ----
# Run completion + visual/typing plugins after the prompt is on screen so startup
# stays ~15-20ms. In non-ZLE shells (`zsh -i -c ...`), run synchronously only if
# needed; interactively, zsh-defer schedules them via `zle -F`.
_load_deferred_plugins() {
  _init_completion
  [[ $HERDR_ENV == 1 ]] || _init_ssh_agent

  # fzf-tab must load after compinit and fzf --zsh so it owns TAB (`^I`)
  if [[ -r $ZSH_PLUGINS_DIR/fzf-tab/fzf-tab.plugin.zsh ]]; then
    source $ZSH_PLUGINS_DIR/fzf-tab/fzf-tab.plugin.zsh
    enable-fzf-tab
  fi

  # zsh-autosuggestions
  if [[ -r $ZSH_PLUGINS_DIR/zsh-autosuggestions/zsh-autosuggestions.zsh ]]; then
    source $ZSH_PLUGINS_DIR/zsh-autosuggestions/zsh-autosuggestions.zsh
    _zsh_autosuggest_start
  fi

  # zsh-autopair (fork-free init)
  if [[ -r $ZSH_PLUGINS_DIR/zsh-autopair/autopair.zsh ]]; then
    export AUTOPAIR_INHIBIT_INIT=1
    export AUTOPAIR_SPC_WIDGET=self-insert
    export AUTOPAIR_BKSPC_WIDGET=backward-delete-char
    export AUTOPAIR_DELWORD_WIDGET=backward-kill-word
    source $ZSH_PLUGINS_DIR/zsh-autopair/autopair.zsh
    zle -N autopair-insert
    zle -N autopair-close
    zle -N autopair-delete
    zle -N autopair-delete-word
    local p rchar
    for p in ${(@k)AUTOPAIR_PAIRS}; do
      bindkey "$p" autopair-insert
      bindkey -M isearch "$p" self-insert
      rchar=${AUTOPAIR_PAIRS[$p]}
      if [[ $p != $rchar ]]; then
        bindkey "$rchar" autopair-close
        bindkey -M isearch "$rchar" self-insert
      fi
    done
    bindkey "^?" autopair-delete
    bindkey "^h" autopair-delete
    bindkey -M isearch "^?" backward-delete-char
    bindkey -M isearch "^h" backward-delete-char
    bindkey -M isearch "^w" backward-delete-word
    # Keep custom backward-kill-word-smart on ^w
    bindkey '^w' backward-kill-word-smart
  fi

  # fast-syntax-highlighting loads last so it wraps all other ZLE widgets
  if [[ -r $ZSH_PLUGINS_DIR/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh ]]; then
    export FAST_WORK_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/fsh
    source $ZSH_PLUGINS_DIR/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh
  fi

  # Re-apply user keybindings so deferred plugins never shadow them
  . $ZDOTDIR/key-bindings.zsh
}

if [[ -r $ZSH_PLUGINS_DIR/zsh-defer/zsh-defer.plugin.zsh ]]; then
  source $ZSH_PLUGINS_DIR/zsh-defer/zsh-defer.plugin.zsh
  # Skip -m (precmd) and -p (reset-prompt) so loading completion/typing plugins
  # does not trigger an extra starship prompt evaluation.
  zsh-defer -m -p -c _load_deferred_plugins
else
  _load_deferred_plugins
fi
