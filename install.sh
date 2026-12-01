#!/bin/zsh
# install.sh: install daily-image on this Mac from this repo. Run it again after changing the code.
#   1. copies the command and the job into ~/.local/bin
#   2. writes the launchd job (~/Library/LaunchAgents/com.user.dailyimage.plist)
#   3. (re)starts the job
# The repo is only for coding. Nothing runs from here, and pictures/history stay in ~/Pictures/DailyImages.
set -eu

REPO=${0:A:h}
BIN="$HOME/.local/bin"
PLIST="$HOME/Library/LaunchAgents/com.user.dailyimage.plist"
LABEL="gui/$(id -u)/com.user.dailyimage"

# 1. copy files (check syntax first, so a broken edit never replaces a working install)
zsh -n "$REPO/bin/daily-image" && zsh -n "$REPO/bin/daily-image.sh"
mkdir -p "$BIN"
for f in daily-image daily-image.sh; do
  [[ -L "$BIN/$f" ]] && rm -f "$BIN/$f"            # replace an old symlink with a real file
  install -m 700 "$REPO/bin/$f" "$BIN/$f"
done
rm -f "$BIN/daily-image.md"                         # docs used to be copied here; now `daily-image docs` opens GitHub
print "Installed: $BIN/daily-image, daily-image.sh"

# 2. launchd job (plutil sets the path, so any characters in it are escaped correctly)
mkdir -p "${PLIST:h}"
cp "$REPO/launchd/com.user.dailyimage.plist.template" "$PLIST.tmp"
/usr/bin/plutil -replace ProgramArguments -json "[$(print -rn -- "$BIN/daily-image.sh" | /usr/bin/jq -Rs .), \"--timer\"]" "$PLIST.tmp"
/usr/bin/plutil -lint -s "$PLIST.tmp"
mv "$PLIST.tmp" "$PLIST"
print "Job:       $PLIST -> $BIN/daily-image.sh"

# 3. (re)start
launchctl bootout "$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
print "Started:   runs at 09:00, 13:00, 19:00 and at login."

[[ ":$PATH:" == *":$BIN:"* ]] || print "\nNote: add $BIN to your PATH, e.g. in ~/.zshrc:  export PATH=\"\$HOME/.local/bin:\$PATH\""
print "\nTry: daily-image help"
