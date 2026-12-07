# Trim oh-my-zsh's fixed startup cost, from outside $ZSH (see ~/.agents/AGENTS.md).
# Everything here must run before oh-my-zsh.sh; delete the file and its source
# line in .zshrc for stock behaviour.

# Skip compinit's security audit: 50-95ms, and `compaudit` finds nothing here.
export ZSH_DISABLE_COMPFIX=true

# `-u` still audits — only `-C` skips it. oh-my-zsh already drops the dump when
# $fpath changes, so the 24h window only delays picking up a new completion.
compinit() {
  unfunction compinit
  autoload -Uz compinit

  local -a fresh=( ${ZSH_COMPDUMP}(N.mh-24) )
  if (( $#fresh )); then
    compinit -C -d "$ZSH_COMPDUMP"
  else
    compinit "$@"
  fi
}

# Load ssh identities on first use instead of at startup (~13ms).
zstyle :omz:plugins:ssh-agent lazy yes

# The update check spawns git on every startup (~5ms) to decide it has nothing
# to do. Run `omz update` by hand instead.
zstyle ':omz:update' mode disabled

# $SHORT_HOST costs a `scutil` call (~7ms) per startup and now only names the
# ssh-agent env cache, so a day-old answer will do. Caching rather than taking
# oh-my-zsh's ${HOST/.*/} fallback: the two disagree here (kangs-MacBook-M4-Pro
# vs kang), and the ssh-agent filename would move.
scutil() {
  if [[ $1 != --get || $2 != LocalHostName ]]; then
    command scutil "$@"
    return
  fi

  local cache=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/localhostname
  local -a fresh=( $cache(N.mh-24) )
  if (( ! $#fresh )); then
    [[ -d ${cache:h} ]] || command mkdir -p ${cache:h} 2>/dev/null
    command scutil --get LocalHostName >| $cache 2>/dev/null
  fi

  [[ -s $cache ]] && print -r -- "$(<$cache)" || command scutil --get LocalHostName
}

# Skip zsh-autopair's stock `autopair-init`, which calls `$(_ap-get-pair $p)` in
# a subshell for every pair, and pre-set the three widget names so `autopair.zsh`
# skips its three `$(bindkey ... | cut ...)` forks (~12ms total).
export AUTOPAIR_INHIBIT_INIT=1
export AUTOPAIR_SPC_WIDGET=self-insert
export AUTOPAIR_BKSPC_WIDGET=backward-delete-char
export AUTOPAIR_DELWORD_WIDGET=backward-kill-word

# fast-syntax-highlighting defaults to ~/.cache/fast-syntax-highlighting and
# falls back to `mkdir -p ~/.cache/fsh` (~4ms) on every startup when that dir
# doesn't exist. Point it at the existing ~/.cache/fsh directory directly.
export FAST_WORK_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/fsh

# `git.plugin.zsh` forks `git version` (~7ms) at startup to check feature gates.
# Cache the answer keyed on the git binary's mtime, then drop the shim in precmd.
git() {
  if [[ $# -eq 1 && $1 == version ]]; then
    local bin=${commands[git]}
    local cache=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/git-version
    if [[ ! -s $cache || $bin -nt $cache ]]; then
      [[ -d ${cache:h} ]] || command mkdir -p ${cache:h} 2>/dev/null
      command git version >| $cache 2>/dev/null
    fi
    [[ -s $cache ]] && { print -r -- "$(<$cache)"; return 0; }
  fi
  command git "$@"
}

# oh-my-zsh calls the shims in subshells, so they cannot unfunction themselves.
_omz_speedups_cleanup() {
  unfunction scutil git 2>/dev/null
  add-zsh-hook -d precmd _omz_speedups_cleanup
  unfunction _omz_speedups_cleanup
}
autoload -Uz add-zsh-hook
add-zsh-hook precmd _omz_speedups_cleanup
