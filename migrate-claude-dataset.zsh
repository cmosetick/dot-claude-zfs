#!/usr/bin/env zsh
# Move ~/.claude onto its own ZFS dataset.
# Run as your normal user (sudo is used for zfs), from a plain terminal,
# with all Claude Code sessions closed.
#
# Default dataset: <dataset mounted at $HOME>/dot-claude
# Override:        DS=pool/some/dataset zsh migrate-claude-dataset.zsh
set -eu
setopt pipefail

SRC=$HOME/.claude
NEW=$HOME/.claude-new
OLD=$HOME/.claude.pre-zfs
STAMP=$(date +%Y-%m-%d_%H%M)

# Only derive the default when $HOME is itself a dataset mountpoint.
# Homes that are plain dirs in a shared dataset would all map to the
# same <shared>/dot-claude, so those must set DS explicitly.
if [[ -z ${DS:-} ]]; then
  read -r parent mp <<< "$(zfs list -H -o name,mountpoint $HOME 2>/dev/null)" || true
  if [[ -z ${mp:-} || $mp != $HOME ]]; then
    print -u2 "$HOME is not its own ZFS dataset; set DS=pool/path/dot-claude explicitly"
    exit 1
  fi
  DS=$parent/dot-claude
fi
if pgrep -x claude >/dev/null; then
  print -u2 "Claude Code is still running, close every session first:"
  pgrep -a -x claude >&2
  exit 1
fi
[[ -d $SRC ]] || { print -u2 "$SRC not found"; exit 1; }
[[ -e $NEW || -e $OLD ]] && { print -u2 "$NEW or $OLD already exists"; exit 1; }
zfs list $DS >/dev/null 2>&1 && { print -u2 "$DS already exists"; exit 1; }

print "Migrating $SRC -> $DS"
sudo zfs create -o mountpoint=$NEW $DS
sudo chown $USER:$(id -gn) $NEW

# -a keeps mtimes: the Claude Code cleanup sweep ages files by mtime
rsync -aHAX --numeric-ids $SRC/ $NEW/
chmod 700 $NEW

manifest() { (cd $1 && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) }
SRC_N=$(find $SRC -type f | wc -l)
NEW_SUMS=$(manifest $NEW)
if (( SRC_N == 0 )) || [[ "$(manifest $SRC)" != "$NEW_SUMS" ]]; then
  print -u2 "sha256 mismatch (or no files), nothing switched. Inspect $NEW, then:"
  print -u2 "  sudo zfs destroy $DS && rmdir $NEW"
  exit 1
fi
print "sha256 verified: $SRC_N files"

trap 'print -u2 "Failed mid-switch. Rollback: sudo zfs set mountpoint=none $DS && mv $OLD $SRC"' ZERR
mv $SRC $OLD
sudo zfs set mountpoint=$SRC $DS
rmdir $NEW 2>/dev/null || true
sudo zfs snapshot $DS@migrated-$STAMP

zfs list -o name,mountpoint,used,compression $DS
print "Done. Old copy kept at $OLD (remove once happy)."
print "Rollback: sudo zfs set mountpoint=none $DS && mv $OLD $SRC"
print "Next: install the units and enable them for $USER (see README)."
