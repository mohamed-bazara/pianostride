#!/bin/zsh
# Removes the developer keychain again (undoes setup-signing.sh).
security delete-keychain "$HOME/Library/Keychains/tastenweg-dev.keychain-db" && rm -f "$(dirname "$0")/.keychain-password"
