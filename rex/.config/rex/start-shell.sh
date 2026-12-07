#!/bin/sh
# Rex Startup command: open every new local terminal in ~/Projects/main
cd "$HOME/Projects/main" || cd "$HOME"
exec /bin/zsh -l
