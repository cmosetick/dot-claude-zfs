#!/usr/bin/env zsh
# Move ~/.claude onto its own Btrfs subvolume. Btrfs sibling of
# ../migrate-claude-dataset.zsh, for homes on Btrfs without ZFS.
# Run as your normal user (sudo is used for the snapshot dir), from a plain
# terminal, with all Claude Code sessions closed.
#
# Snapshots go to SNAPDIR (default ~/.claude-snapshots, root-owned, 755).
# Refuses unless $HOME and ~/.claude are plain directories on Btrfs, so a
# ~/.claude that is a ZFS dataset or any other mount is never touched.
set -eu
setopt pipefail

SRC=$HOME/.claude
NEW=$HOME/.claude-new
OLD=$HOME/.claude.pre-btrfs
SNAPDIR=${SNAPDIR:-$HOME/.claude-snapshots}
STAMP=$(date +%Y-%m-%d_%H%M)
die() { print -u2 "$1"; exit 1 }

[[ -d $SRC ]] || die "$SRC not found"
fs=$(stat -f -c %T $HOME)
[[ $fs == btrfs ]] || die "$HOME is on '$fs', not Btrfs. For ZFS use migrate-claude-dataset.zsh."
mountpoint -q $SRC && die "$SRC is already a mountpoint (ZFS dataset or other filesystem); refusing"
fs=$(stat -f -c %T $SRC)
[[ $fs == btrfs ]] || die "$SRC is on '$fs', not Btrfs; refusing"
[[ $(stat -c %i $SRC) == 256 ]] && die "$SRC is already a Btrfs subvolume; nothing to do"
if pgrep -x claude >/dev/null; then
  print -u2 "Claude Code is still running, close every session first:"
  pgrep -a -x claude >&2
  exit 1
fi
[[ -e $NEW || -e $OLD ]] && die "$NEW or $OLD already exists"
[[ -e $SNAPDIR ]] && die "$SNAPDIR already exists"

print "Migrating $SRC -> Btrfs subvolume"
btrfs subvolume create $NEW >/dev/null

# -a keeps mtimes: the Claude Code cleanup sweep ages files by mtime
rsync -aHAX --numeric-ids $SRC/ $NEW/
chmod 700 $NEW

manifest() { (cd $1 && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) }
SRC_N=$(find $SRC -type f | wc -l)
NEW_SUMS=$(manifest $NEW)
if (( SRC_N == 0 )) || [[ "$(manifest $SRC)" != "$NEW_SUMS" ]]; then
  print -u2 "sha256 mismatch (or no files), nothing switched. Inspect $NEW, then:"
  print -u2 "  sudo btrfs subvolume delete $NEW"
  exit 1
fi
print "sha256 verified: $SRC_N files"

trap 'print -u2 "Failed mid-switch. Rollback: mv $SRC $NEW; mv $OLD $SRC"' ZERR
mv $SRC $OLD
mv $NEW $SRC
sudo install -d -o root -g root -m 755 $SNAPDIR
sudo btrfs subvolume snapshot -r $SRC $SNAPDIR/migrated-$STAMP >/dev/null

sudo btrfs subvolume show $SRC | head -3
print "Done. Old copy kept at $OLD (remove once happy)."
print "Rollback: mv $SRC $NEW && mv $OLD $SRC"
print "Next: install the btrfs units and enable them for $USER (see btrfs/README.md)."
