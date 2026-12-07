# Async right prompt: computes git_master_status (stacked branch position +
# ahead/behind vs base) in a background subprocess and paints RPROMPT via
# `zle -F`, keeping Starship synchronous on the left prompt only.

zmodload zsh/system 2>/dev/null

typeset -g _rprompt_git_status=""
typeset -g _rprompt_git_pwd=""
typeset -gi _rprompt_fd=-1
typeset -gi _rprompt_pid=0

_rprompt_format() {
  if [[ -n $_rprompt_git_status ]]; then
    RPROMPT="%F{red}${_rprompt_git_status}%f %B%F{yellow}%D{%H:%M:%S}%f%b "
  else
    RPROMPT="%B%F{yellow}%D{%H:%M:%S}%f%b "
  fi
}

_rprompt_in_git_repo() {
  local dir=$PWD
  while [[ $dir != / ]]; do
    [[ -e $dir/.git ]] && return 0
    dir=${dir:h}
  done
  [[ -e /.git ]]
}

_rprompt_compute_git_master_status() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0

  # remote default branch, e.g. origin/main
  local base
  base=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || echo 'origin/master')

  local current_branch
  current_branch=$(git symbolic-ref --short HEAD 2>/dev/null)

  # stacked branch: show position like GitLab's "1 of 2", compare against the
  # parent recorded by `git stack-parent`
  local label='' pos total
  if [[ -n $current_branch ]]; then
    read -r pos total < <(git config --get-regexp '^branch\..*\.stackparent$' | awk -v cur="$current_branch" '
      { b = substr($1, 8, length($1) - 19); parent[b] = $2; child[$2] = b }
      END {
        u = 0; b = cur; while ((b in parent) && u < 20) { b = parent[b]; u++ }
        d = 0; b = cur; while ((b in child) && d < 20) { b = child[b]; d++ }
        print u + 1, u + 1 + d
      }')
    (( total > 1 )) && label=$'\uebd2'" $pos/$total "
  fi

  local parent=''
  [[ -n $current_branch ]] && parent=$(git config "branch.$current_branch.stackParent" 2>/dev/null)
  if [[ -n $parent ]]; then
    # remote branch deleted after fetch --prune: the parent was likely merged
    if ! git rev-parse -q --verify "refs/remotes/origin/$parent" >/dev/null; then
      print -rn -- "${label}gone"
      return 0
    fi
    base=$parent
    git rev-parse -q --verify "refs/heads/$parent" >/dev/null || base="origin/$parent"
  fi

  if [[ -n $current_branch && $current_branch != "${base#origin/}" ]]; then
    if git merge-base --is-ancestor HEAD "$base" 2>/dev/null; then
      print -rn -- "${label}merged"
      return 0
    fi
  fi

  local ahead behind
  ahead=$(git rev-list --count "$base"..HEAD 2>/dev/null || echo "0")
  behind=$(git rev-list --count HEAD.."$base" 2>/dev/null || echo "0")

  if (( ahead > 0 && behind > 0 )); then
    print -rn -- "${label}⇡${ahead}⇣${behind}"
  elif (( ahead > 0 )); then
    print -rn -- "${label}⇡${ahead}"
  elif (( behind > 0 )); then
    print -rn -- "${label}⇣${behind}"
  else
    print -rn -- "${label% }"
  fi
}

_rprompt_callback() {
  emulate -L zsh
  local fd=$1 err=$2
  if [[ -z $err || $err == hup ]]; then
    local out=''
    IFS= read -r -u $fd -d '' out
    exec {fd}<&-
    zle -F $fd
    _rprompt_fd=-1
    _rprompt_pid=0
    if [[ $out != $_rprompt_git_status ]]; then
      _rprompt_git_status=$out
      _rprompt_format
      zle && zle .reset-prompt
    fi
  else
    exec {fd}<&- 2>/dev/null
    zle -F $fd
    _rprompt_fd=-1
    _rprompt_pid=0
  fi
}

_rprompt_precmd() {
  # Cancel any in-flight worker from a previous prompt.
  if (( _rprompt_fd != -1 )); then
    zle -F $_rprompt_fd 2>/dev/null
    exec {_rprompt_fd}<&- 2>/dev/null
    (( _rprompt_pid > 0 )) && kill -TERM $_rprompt_pid 2>/dev/null
    _rprompt_fd=-1
    _rprompt_pid=0
  fi

  if ! _rprompt_in_git_repo; then
    _rprompt_git_status=""
    _rprompt_git_pwd=""
    _rprompt_format
    return 0
  fi

  # Clear previous repo's status when switching directories.
  if [[ $PWD != $_rprompt_git_pwd ]]; then
    _rprompt_git_status=""
    _rprompt_git_pwd=$PWD
  fi

  _rprompt_format

  local fd
  exec {fd}< <(
    builtin print -r -- ${sysparams[pid]}
    _rprompt_compute_git_master_status
  )
  _rprompt_fd=$fd
  IFS= read -r -u $fd _rprompt_pid
  zle -F $fd _rprompt_callback
}

autoload -Uz add-zsh-hook
add-zsh-hook precmd _rprompt_precmd
