#!/bin/sh
# Puts a built app into a folder of applications, in place of any older copy. `make install` calls it.
#
#     scripts/install.sh <built Wavelight.app> <folder>
set -eu

app=$1
folder=$2
target="$folder/Wavelight.app"

fail() {
    echo "$1" >&2
    exit 1
}

mkdir -p "$folder" || fail "Cannot make the folder $folder."

# Replacing an app under its own feet could lose what it is doing, an export for one.
if [ -e "$target/Contents/MacOS/Wavelight" ] && lsof -a -d txt -t "$target/Contents/MacOS/Wavelight" >/dev/null 2>&1
then
    fail "Wavelight is running from $folder. Quit it, then run make install again."
fi

# Both the new copy and the old one wait here, on the same disk as the target, so that each move is a rename.
work=$(mktemp -d "$folder/.wavelight-install.XXXXXX") ||
    fail "Cannot write to $folder. To install for yourself only: make install APPLICATIONS=\"\$HOME/Applications\""
finish() {
    # Never leave no copy at all: the old one goes back if the new one did not arrive.
    if [ -e "$work/old.app" ] && [ ! -e "$target" ]; then
        mv "$work/old.app" "$target" || {
            echo "The old copy is in $work/old.app." >&2
            return
        }
    fi
    rm -rf "$work"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM

# The whole copy is made before the old one is touched, and nothing of the old one is mixed into it.
ditto "$app" "$work/Wavelight.app" || fail "Could not copy the app into $folder. Any older copy is as it was."
if [ -e "$target" ]; then
    mv "$target" "$work/old.app" || fail "Could not move the older copy aside. It is as it was."
fi
mv "$work/Wavelight.app" "$target" || fail "Could not put the new copy in place."
# So that the Finder and the Dock look at the icon again.
touch "$target"
echo "Installed $target"
