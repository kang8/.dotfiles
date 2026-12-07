# Cache `eval "$(tool init …)"` blocks, whose output only changes when the tool
# is upgraded — so key the cache on the binary and regenerate when it is newer.
#
#   eval "$(atuin init zsh)"   ->   _evalcache atuin init zsh
#
# `evalcache-clear` throws everything away if a cache goes stale anyway.

typeset -g ZSH_EVALCACHE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/evalcache

_evalcache() {
  # Check absolute paths directly to avoid populating the $commands hash early.
  local bin=$1
  if [[ $bin != /* ]]; then
    bin=${commands[$bin]:-}
  fi
  [[ -x $bin ]] || return 0

  local key=${${(j:-:)@}//[^A-Za-z0-9_-]/_}
  local cache=$ZSH_EVALCACHE_DIR/$key.zsh

  local -a deps=($bin)
  [[ -f $2 ]] && deps+=($2)

  local stale=0 dep
  if [[ ! -s $cache ]]; then
    stale=1
  else
    for dep in $deps; do
      [[ $dep -nt $cache ]] && { stale=1; break; }
    done
  fi

  if (( stale )); then
    [[ -d $ZSH_EVALCACHE_DIR ]] || command mkdir -p $ZSH_EVALCACHE_DIR 2>/dev/null
    # Write via a temp file: a half-written cache would break every later shell
    if ! "$@" >| $cache.$$ 2>/dev/null || [[ ! -s $cache.$$ ]]; then
      command rm -f $cache.$$
      eval "$("$@")"
      return
    fi
    command mv -f $cache.$$ $cache
    zcompile -R -- $cache 2>/dev/null
  fi

  source $cache
}

evalcache-clear() {
  command rm -rf -- $ZSH_EVALCACHE_DIR
  print -r -- "evalcache: cleared $ZSH_EVALCACHE_DIR"
}
