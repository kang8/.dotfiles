# Core interactive shell defaults, completion setup, and lightweight helpers
# (replaces oh-my-zsh libs + the few built-in plugin features actually used).

autoload -Uz add-zsh-hook

# ---- Options ----
setopt AUTO_CD
setopt AUTO_PUSHD
setopt PUSHD_MINUS
setopt MULTIOS
setopt LONG_LIST_JOBS
setopt INTERACTIVE_COMMENTS
setopt EXTENDED_HISTORY
setopt HIST_EXPIRE_DUPS_FIRST
setopt HIST_VERIFY

unsetopt MENU_COMPLETE
unsetopt FLOW_CONTROL
setopt AUTO_MENU
setopt COMPLETE_IN_WORD
setopt ALWAYS_TO_END

WORDCHARS=''

# ---- Directory navigation shortcuts ----
alias -g ...='../..'
alias -g ....='../../..'
alias -g .....='../../../..'
alias -g ......='../../../../..'
alias -- -='cd -'
alias 1='cd -1'
alias 2='cd -2'
alias 3='cd -3'
alias 4='cd -4'
alias 5='cd -5'
alias 6='cd -6'
alias 7='cd -7'
alias 8='cd -8'
alias 9='cd -9'
alias md='mkdir -p'
alias rd='rmdir'

d() {
  if [[ -n $1 ]]; then
    dirs "$@"
  else
    dirs -v | head -n 10
  fi
}

# ---- Completion ----
# Rebuilds compdump only when missing or older than 24h; otherwise `compinit -C`
# skips auditing and directory scanning.
_init_completion() {
  zmodload -i zsh/complist
  autoload -Uz compinit

  local dump=${ZSH_COMPDUMP:-$ZDOTDIR/.zcompdump-$ZSH_VERSION}
  local -a fresh=( ${dump}(N.mh-24) )
  if (( $#fresh )); then
    compinit -C -d "$dump"
  else
    compinit -u -d "$dump"
    { zcompile -R -- "$dump" 2>/dev/null } &!
  fi

  bindkey -M menuselect '^o' accept-and-infer-next-history
  zstyle ':completion:*:*:*:*:*' menu select
  zstyle ':completion:*' matcher-list 'm:{[:lower:][:upper:]}={[:upper:][:lower:]}' 'r:|=*' 'l:|=* r:|=*'
  zstyle ':completion:*' special-dirs true
  zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
  zstyle ':completion:*:*:kill:*:processes' list-colors '=(#b) #([0-9]#) ([0-9a-z-]#)*=01;34=0=01'
  zstyle ':completion:*:*:*:*:processes' command "ps -u $USERNAME -o pid,user,comm -w -w"
  zstyle ':completion:*:cd:*' tag-order local-directories directory-stack path-directories
  zstyle ':completion:*' use-cache yes
  zstyle ':completion:*' cache-path "${XDG_CACHE_HOME:-$HOME/.cache}/zsh/zcompcache"
  zstyle '*' single-ignored show

  compdef _dirs d
}

# ---- Keymap & standard navigation bindings ----
bindkey -v

autoload -Uz up-line-or-beginning-search down-line-or-beginning-search edit-command-line
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
zle -N edit-command-line

for km in emacs viins vicmd; do
  bindkey -M $km '^[[A' up-line-or-beginning-search
  bindkey -M $km '^[[B' down-line-or-beginning-search
  [[ -n ${terminfo[kcuu1]} ]] && bindkey -M $km "${terminfo[kcuu1]}" up-line-or-beginning-search
  [[ -n ${terminfo[kcud1]} ]] && bindkey -M $km "${terminfo[kcud1]}" down-line-or-beginning-search
  [[ -n ${terminfo[kpp]} ]] && bindkey -M $km "${terminfo[kpp]}" up-line-or-history
  [[ -n ${terminfo[knp]} ]] && bindkey -M $km "${terminfo[knp]}" down-line-or-history
  [[ -n ${terminfo[khome]} ]] && bindkey -M $km "${terminfo[khome]}" beginning-of-line
  [[ -n ${terminfo[kind]} ]] && bindkey -M $km "${terminfo[kind]}" end-of-line
  [[ -n ${terminfo[kcbt]} ]] && bindkey -M $km "${terminfo[kcbt]}" reverse-menu-complete
  [[ -n ${terminfo[kdch1]} ]] && bindkey -M $km "${terminfo[kdch1]}" delete-char || bindkey -M $km '^[[3~' delete-char
  bindkey -M $km '^?' backward-delete-char
  bindkey -M $km '^[[1;5C' forward-word
  bindkey -M $km '^[[1;5D' backward-word
  bindkey -M $km '^[[3;5~' kill-word
done
bindkey -M vicmd 'vv' edit-command-line
bindkey '^P' up-history
bindkey '^N' down-history

# ---- Sudo widget ([Esc][Esc]) ----
sudo-command-line() {
  [[ -z $BUFFER ]] && LBUFFER="$(fc -ln -1)"
  local WHITESPACE=""
  if [[ ${LBUFFER:0:1} == " " ]]; then
    WHITESPACE=" "
    LBUFFER="${LBUFFER:1}"
  fi
  case "$BUFFER" in
    sudo\ *) LBUFFER="${LBUFFER#sudo }" ;;
    *) LBUFFER="sudo $LBUFFER" ;;
  esac
  LBUFFER="${WHITESPACE}${LBUFFER}"
  zle && zle redisplay
}
zle -N sudo-command-line
for km in emacs vicmd viins; do
  bindkey -M $km '\e\e' sudo-command-line
done

# ---- Python auto-venv (supports PYTHON_AUTO_VRUN_RECURSIVE) ----
: ${PYTHON_VENV_NAME:=venv}
typeset -gaU PYTHON_VENV_NAMES
(( $#PYTHON_VENV_NAMES )) || PYTHON_VENV_NAMES=($PYTHON_VENV_NAME venv .venv)

vrun() {
  local name=${1:-}
  if [[ -z $name ]]; then
    for name in $PYTHON_VENV_NAMES; do
      [[ -d ${name:P} ]] && { vrun "$name"; return $?; }
    done
    print -u2 "Error: no virtual environment found in current directory"
    return 1
  fi
  local venvpath=${name:P}
  if [[ ! -f $venvpath/bin/activate ]]; then
    print -u2 "Error: '$name' is not a proper virtual environment"
    return 1
  fi
  source "$venvpath/bin/activate" && print "Activated virtual environment $name"
}

mkv() {
  local name=${1:-$PYTHON_VENV_NAME}
  python3 -m venv "$name" || return
  print -u2 "Created venv in '${name:P}'"
  vrun "$name"
}

if [[ $PYTHON_AUTO_VRUN == true ]]; then
  auto_vrun() {
    if (( $+functions[deactivate] )) && [[ $PWD != ${VIRTUAL_ENV:h}* ]]; then
      deactivate >/dev/null 2>&1
    fi
    if [[ $PWD != ${VIRTUAL_ENV:h} ]]; then
      local file
      for file in "${^PYTHON_VENV_NAMES[@]}"/bin/activate(N.); do
        (( $+functions[deactivate] )) && deactivate >/dev/null 2>&1
        source "$file" >/dev/null 2>&1
        return
      done
      if [[ $PYTHON_AUTO_VRUN_RECURSIVE == true ]]; then
        local search_dir=${PWD:h}
        while [[ $search_dir != / && $search_dir != . && $search_dir != $HOME ]]; do
          for file in "${search_dir}/"${^PYTHON_VENV_NAMES[@]}"/bin/activate"(N.); do
            [[ ${file:h:h:A} == ${VIRTUAL_ENV:A} ]] && return
            (( $+functions[deactivate] )) && deactivate >/dev/null 2>&1
            source "$file" >/dev/null 2>&1
            return
          done
          search_dir=${search_dir:h}
        done
      fi
    fi
  }
  add-zsh-hook chpwd auto_vrun
  auto_vrun
fi

# ---- SSH agent reuse (lazy: never calls ssh-add at startup) ----
_init_ssh_agent() {
  local host_cache=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/localhostname
  local -a fresh=( $host_cache(N.mh-24) )
  if (( ! $#fresh )); then
    [[ -d ${host_cache:h} ]] || command mkdir -p ${host_cache:h} 2>/dev/null
    command scutil --get LocalHostName >| $host_cache 2>/dev/null
  fi
  local short_host
  [[ -s $host_cache ]] && short_host=$(<$host_cache) || short_host=${HOST/.*/}
  local env_file="$HOME/.ssh/environment-$short_host"

  if [[ -f $env_file ]]; then
    source "$env_file" >/dev/null
    if [[ -n $SSH_AUTH_SOCK && -S $SSH_AUTH_SOCK ]]; then
      local REPLY
      if zmodload zsh/net/socket 2>/dev/null && zsocket "$SSH_AUTH_SOCK" 2>/dev/null; then
        exec {REPLY}>&-
        return 0
      fi
    fi
  fi

  [[ -d $HOME/.ssh ]] || return 0
  command ssh-agent -s | sed '/^echo/d' >! "$env_file"
  chmod 600 "$env_file"
  source "$env_file" >/dev/null
}

# ---- Git branch helpers used by aliases ----
git_main_branch() {
  command git rev-parse --git-dir &>/dev/null || return
  local ref remote
  for ref in refs/{heads,remotes/{origin,upstream}}/{main,trunk,mainline,default,stable,master}; do
    if command git show-ref -q --verify "$ref"; then
      print -r -- ${ref:t}
      return 0
    fi
  done
  for remote in origin upstream; do
    ref=$(command git rev-parse --abbrev-ref "$remote/HEAD" 2>/dev/null)
    if [[ $ref == $remote/* ]]; then
      print -r -- ${ref#"$remote/"}
      return 0
    fi
  done
  print -r -- master
  return 1
}

git_develop_branch() {
  command git rev-parse --git-dir &>/dev/null || return
  local branch
  for branch in dev devel develop development; do
    if command git show-ref -q --verify "refs/heads/$branch"; then
      print -r -- "$branch"
      return 0
    fi
  done
  print -r -- develop
  return 1
}

git_current_branch() {
  command git symbolic-ref --short HEAD 2>/dev/null || command git rev-parse --short HEAD 2>/dev/null
}

# ---- Terminal window/tab title + OSC 7 cwd ----
_term_title() {
  setopt localoptions nopromptsubst
  [[ -n ${INSIDE_EMACS:-} && $INSIDE_EMACS != vterm ]] && return
  local tab=$1 win=${2:-$1}
  case $TERM in
    xterm*|rxvt*|alacritty*|wezterm*|foot*|contour*|tmux*|screen*)
      print -On "\e]2;${win:q}\a\e]1;${tab:q}\a"
      ;;
  esac
}
_term_title_precmd() { _term_title "%15<..<%~%<<" "%n@%m:%~" }
_term_title_preexec() {
  local cmd=${1[(wr)^(*=*|sudo|ssh|mosh|-*)]:gs/%/%%}
  local line=${2:gs/%/%%}
  _term_title "$cmd" "%100>...>${line}%<<"
}
if [[ -z ${INSIDE_EMACS:-} || $INSIDE_EMACS == vterm ]]; then
  add-zsh-hook precmd _term_title_precmd
  add-zsh-hook preexec _term_title_preexec
fi

# ---- Commonly used aliases migrated from OMZ plugins ----
alias g='git'
alias gb='git branch'
alias gc='git commit --verbose'
alias gc!='git commit --verbose --amend'
alias gca='git commit --verbose --all'
alias gcl='git clone --recurse-submodules'
alias gcm='git checkout $(git_main_branch)'
alias gcd='git checkout $(git_develop_branch)'
alias gcn='git commit --verbose --no-edit'
alias gcn!='git commit --verbose --no-edit --amend'
alias gcp='git cherry-pick'
alias gf='git fetch'
alias glg='git log --stat'
alias glog='git log --oneline --decorate --graph'
alias gm='git merge'
alias gmc='git merge --continue'
alias gp='git push'
alias gpd='git push --dry-run'
alias gpf!='git push --force'
alias gpr='git pull --rebase'
alias gr='git remote'
alias gra='git remote add'
alias grb='git rebase'
alias grba='git rebase --abort'
alias grbom='git rebase origin/$(git_main_branch)'
alias grh='git reset'
alias groh='git reset origin/$(git_current_branch) --hard'
alias gsh='git show'
alias gsu='git submodule update'
alias gts='git tag --sign'
alias gwip='git add -A; git commit --no-verify --no-gpg-sign --message "--wip-- [skip ci]"'
alias gwtls='git worktree list'

alias bci='brew info --cask'
alias bi='brew install'
alias bs='brew search'
alias bu='brew update'
alias bubo='brew update && brew outdated'
alias bup='brew upgrade'
alias bubu='bubo && bup'
alias buz='brew uninstall --zap'

alias tf='terraform'
alias tfa='terraform apply'
alias tfd='terraform destroy'
alias tff='terraform fmt'
alias tfi='terraform init'
alias tfiu='terraform init -upgrade'
alias tfo='terraform output'
alias tfp='terraform plan'
alias tfv='terraform validate'

alias k='kubectl'
alias dc='deno compile'
alias py='python3'
alias pygrep='grep -nr --include="*.py"'
