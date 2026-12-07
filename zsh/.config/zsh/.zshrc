. $ZDOTDIR/env.zsh

plugins=(
    brew
    vi-mode
    git
    fast-syntax-highlighting
    zsh-autosuggestions
    docker
    docker-compose
    sudo
    fzf-tab
    rust
    gh
    npm
    macos
    deno
    zsh-autopair
    ssh-agent
    python
    command-not-found
    terraform
    kubectl
    direnv
)

# zsh-completions setup
fpath+=${ZSH_CUSTOM:-${ZSH:-~/.oh-my-zsh}/custom}/plugins/zsh-completions/src
# sentry, and anything else dropping a completion into the XDG data dir
fpath+=$HOME/.local/share/zsh/site-functions

. $ZDOTDIR/omz-speedups.zsh
. $ZSH/oh-my-zsh.sh

# Fork-free replacement for zsh-autopair's `autopair-init` (AUTOPAIR_INHIBIT_INIT=1).
if (( $+functions[autopair-insert] )); then
  () {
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
    bindkey "^w" autopair-delete-word
    bindkey -M isearch "^?" backward-delete-char
    bindkey -M isearch "^h" backward-delete-char
    bindkey -M isearch "^w" backward-delete-word
  }
fi

# Dropped from `plugins` above so its lua init (~22ms) goes through `_evalcache`.
if [[ -r ${ZSH_CUSTOM:-$ZSH/custom}/plugins/z.lua/z.lua ]] && (( $+commands[lua] )); then
  export _ZL_FZF_FLAG=${_ZL_FZF_FLAG:-"-e"}
  _evalcache lua ${ZSH_CUSTOM:-$ZSH/custom}/plugins/z.lua/z.lua --init zsh once enhanced fzf
  alias zz='z -i'
  alias zc='z -c'
  alias zf='z -I'
  alias zb='z -b'
  alias zbi='z -b -i'
  alias zbf='z -b -I'
  alias zh='z -I -t .'
  alias zzc='zz -c'
fi

# Dropped from `plugins` above so their init can be cached: for fzf >= 0.48 the
# plugin is just `eval "$(fzf --zsh)"`, and starship's is `starship init zsh`.
_evalcache fzf --zsh
enable-fzf-tab # fzf --zsh binds TAB; in the plugin list fzf-tab took it back

unset ZSH_THEME # starship replaces the oh-my-zsh theme
# Cache starship's continuation prompt (PROMPT2) so sourcing starship init does
# not fork `starship prompt --continuation` (~5ms) on every shell startup.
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
    # Temporarily shadow the starship binary path during init so the trailing
    # PROMPT2="$(/opt/homebrew/bin/starship prompt --continuation)" reads cache.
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

. $ZDOTDIR/gpg-agent.zsh
. $ZDOTDIR/vim-mode.zsh
. $ZDOTDIR/vim-switch.zsh
. $ZDOTDIR/widgets.zsh
. $ZDOTDIR/key-bindings.zsh
. $ZDOTDIR/alias.zsh
. $ZDOTDIR/local-zshrc.zsh

# TODO: send a PR to oh-my-zsh for support atuin
# atuin setup
export ATUIN_NOBIND="true"
# Generate UUIDv7 in pure zsh so `atuin init zsh` does not fork `atuin uuid` (~8ms).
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

# https://github.com/hchbaw/zce.zsh
. $ZDOTDIR/zce.zsh
zstyle ':zce:*' search-case smartcase

# TODO: send a PR to oh-my-zsh for support navi
# navi setup
_evalcache navi widget zsh

# wt https://github.com/max-sixty/worktrunk
_evalcache wt config shell init zsh
