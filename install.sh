#!/bin/bash
# Mac side setup: puts `ink` on the PATH, links the Claude Code skill, makes the
# per-device SSH keys. Safe to run again.
set -eu
REPO="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$HOME/.local/bin" "$HOME/.claude/skills"
ln -sf "$REPO/ink" "$HOME/.local/bin/ink"
ln -sfn "$REPO/skill/ereader" "$HOME/.claude/skills/ereader"

for dev in kindle kobo; do
    key="$HOME/.ssh/${dev}_ed25519"
    [ -f "$key" ] || ssh-keygen -q -t ed25519 -f "$key" -N '' -C "ink-$dev"
done

case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Add ~/.local/bin to your PATH." ;; esac
echo "Done. Next: copy ~/.ssh/kindle_ed25519.pub (or kobo_) to the reader, see README step 3."
