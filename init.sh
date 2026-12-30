#!/usr/bin/env bash
set -Eeuo pipefail

# setup
mkdir -p ~/.config/lazygit || true
mkdir -p ~/.local/bin || true
# Ensure ~/.codex and ~/.pi/agent/extensions exist so stow folds into them
# (links individual files) instead of turning the whole dir into a symlink and
# polluting the repo with runtime data (sqlite, sessions, auth, logs).
mkdir -p ~/.codex/rules ~/.claude
mkdir -p ~/.pi/agent/extensions || true
# Same folding trick for ~/.agents/skills: third-party skills live here as real
# directories (restored from the Skillfile), ours arrive as stow symlinks.
mkdir -p ~/.agents/skills || true
cp -n .env.example .env || true

########
# stow
########
echo "stow beginning!!!"

for dir in */; do
    package=${dir%/}
    grep -Fxq -- "$package" .stow-exclude && continue
    echo "  stow $package"
    stow "$package"
done

# Seed files rewritten by the local tools without replacing local edits.
mkdir -p ~/.gemini/antigravity-cli
cp -n agy/.gemini/antigravity-cli/settings.json ~/.gemini/antigravity-cli/ || true
cp -n claude/.claude/settings.json ~/.claude/ || true
cp -n codex/.codex/hooks.json ~/.codex/ || true
cp -n codex/.codex/rules/default.rules ~/.codex/rules/ || true

# Seed codex's config on a fresh machine only. config.toml is stow-ignored (see
# codex/.stow-local-ignore) because Codex owns/rewrites it in place; `-n` never
# clobbers an existing live file, so re-runs are safe.
cp -n codex/.codex/config.toml ~/.codex/config.toml || true

# settings.json and hooks.json call herdr-agent-state.sh, which herdr generates
# (git-ignored). Install only when it is missing or outdated, because every
# install rewrites hooks.json.
if command -v herdr &> /dev/null; then
    herdr_status=$(herdr integration status 2>/dev/null || true)
    for target in claude codex; do
        grep -q "^${target}: current" <<<"$herdr_status" ||
            herdr integration install "$target" || true
    done
fi

# Third-party skills are git-ignored (see .gitignore); rebuild them from the
# lock file. Skipped when they are already present, since it hits the network.
if [[ ! -d ~/.agents/skills || -z "$(ls -A ~/.agents/skills 2>/dev/null)" ]]; then
    echo "restoring third-party skills..."
    ~/.agents/restore-skills.sh || true
fi

# Fan ~/.agents/skills out to each harness. Claude Code hardcodes its scan roots
# to .claude/skills and ~/.claude/skills and never looks at ~/.agents, so every
# skill needs its own link rather than one directory link. Real directories are
# left alone: that is how a harness keeps a local-only skill out of the repo.
for harness in ~/.claude/skills ~/.codex/skills; do
    [[ -L "$harness" ]] && rm "$harness"
    mkdir -p "$harness"
    # drop links to skills that no longer exist upstream
    find "$harness" -maxdepth 1 -type l ! -exec test -e {} \; -delete
    for skill in ~/.agents/skills/*/; do
        name=$(basename "$skill")
        # if/else, not `[[ … ]] && continue`: on a real directory ln -sfn puts the
        # link *inside* it, so a skipped guard silently nests <name>/<name>.
        # Absolute, not ../../: the relative form hardcodes a depth of two and
        # would silently dangle for a harness nested any deeper. These links are
        # regenerated per machine, so there is nothing to gain by keeping them
        # relocatable.
        if [[ -d "$harness/$name" && ! -L "$harness/$name" ]]; then
            :
        else
            ln -sfn "${HOME}/.agents/skills/$name" "$harness/$name"
        fi
    done
done

# The apple-reminders skill ships its CLI as Swift source; build.sh skips an up-to-date binary.
if command -v swiftc &> /dev/null; then
    agents/.agents/skills/apple-reminders/build.sh || true
fi

# Restore Yazi's plugins at the revisions locked in yazi/.config/yazi/package.toml.
# The plugins/ directory is git-ignored, so this is what a fresh machine needs
# (it replaces the ranger_devicons submodule the old ranger config carried).
# Must run after stow, since `ya` reads ~/.config/yazi.
if command -v ya &> /dev/null; then
    echo "restoring yazi plugins..."
    ya pkg install || true
fi

zsh ~/.zshrc

########
# ZSH
########
ZSH_PLUGINS_DIR="${HOME}/.local/share/zsh/plugins"
mkdir -p "${ZSH_PLUGINS_DIR}"

install_zsh_plugin() {
    local name=$1 repo=$2
    local dest="${ZSH_PLUGINS_DIR}/${name}"
    if [[ -d "$dest" ]]; then
        echo "${name} is already installed."
    else
        echo "Install zsh plugin: ${name}..."
        git clone --depth=1 "$repo" "$dest"
    fi
}

install_zsh_plugin zsh-defer https://github.com/romkatv/zsh-defer.git
install_zsh_plugin zsh-autosuggestions https://github.com/zsh-users/zsh-autosuggestions
install_zsh_plugin fzf-tab https://github.com/Aloxaf/fzf-tab.git
install_zsh_plugin z.lua https://github.com/skywind3000/z.lua.git
install_zsh_plugin zsh-autopair https://github.com/hlissner/zsh-autopair
install_zsh_plugin fast-syntax-highlighting https://github.com/zdharma-continuum/fast-syntax-highlighting.git
install_zsh_plugin zsh-completions https://github.com/zsh-users/zsh-completions.git

######## neovim ########
echo "\n"
echo "neovim beginning!!!"
echo "\n"
if [[ -d ~/.config/nvim ]];then
    echo "~/.config/nvim is already installed."
else
    git clone --depth=1 git@github.com:kang8/.vimrc.git ~/.config/nvim
fi

########
# gpg
########
echo "\n"
echo "gpg beginning!!!"
echo "\n"

# create ~/.gnupg/
gpg -k

if [[ -d ~/kang/gpg-key-ring ]]; then
    echo "~/kang/gpg-key-ring is already installed."
else
    git clone --depth=1 git@github.com:kang8/gpg-key-ring.git ~/kang/gpg-key-ring
fi

stow gnupg

# Create symlink for pinentry-mac to support both Apple Silicon and Intel
ln -sf "$(brew --prefix pinentry-mac)/bin/pinentry-mac" ~/.local/bin/pinentry-mac

########
# MacOS setting
########
# Disable the .DS file creation
defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true
defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true

# Show the path bar in the Finder
defaults write com.apple.finder "ShowPathbar" -bool "true" && killall Finder

# Show hidden files in the Finder
defaults write com.apple.finder "AppleShowAllFiles" -bool "true" && killall Finder

########
# Miscellaneous items
########

# Make these files immutable to prevent external programs from modifying them
chflags uimmutable ~/.zprofile
chflags -h uimmutable ~/.zshrc # Use `-h` flag for symbolic links to change the link's flags rather than the target file
# `chflags nouimmutable ~/.zprofile` If you want to modify them
