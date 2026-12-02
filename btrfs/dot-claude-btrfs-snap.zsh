#!/usr/bin/zsh
# Rotating read-only Btrfs snapshots of one user's ~/.claude subvolume.
# Btrfs sibling of ../dot-claude-snap.zsh; same tags and retention.
# Usage: dot-claude-btrfs-snap.zsh <user> [presleep]
# Called by the dot-claude-btrfs-snap*@<user> systemd units.
#
# Optional /etc/dot-claude-btrfs/<user>.conf: SUB, SNAPDIR, KEEP_* overrides.
# Safety: refuses unless SUB is a Btrfs subvolume root, and only ever
# deletes auto-<kind>-* subvolumes directly inside SNAPDIR. Never rm -rf.
# Install: /usr/local/sbin/dot-claude-btrfs-snap.zsh (root, 755)
set -eu
setopt pipefail

U=${1:?usage: dot-claude-btrfs-snap.zsh <user> [presleep]}
MODE=${2:-}
H=$(getent passwd $U | cut -d: -f6)
[[ -n $H ]] || { print -u2 "unknown user: $U"; exit 1; }
die() { print -u2 "$1"; exit 1 }

SUB=${SUB:-$H/.claude}
SNAPDIR=${SNAPDIR:-$H/.claude-snapshots}
KEEP_HOURLY=${KEEP_HOURLY:-24}
KEEP_DAILY=${KEEP_DAILY:-14}
KEEP_WEEKLY=${KEEP_WEEKLY:-8}
KEEP_MONTHLY=${KEEP_MONTHLY:-12}
KEEP_PRESLEEP=${KEEP_PRESLEEP:-14}

isvol() { [[ $(stat -f -c %T $1 2>/dev/null) == btrfs && $(stat -c %i $1) == 256 ]] }

fs=$(stat -f -c %T $SUB 2>/dev/null || true)
[[ $fs == btrfs ]] || die "$SUB is on '$fs', not Btrfs; refusing"
isvol $SUB || die "$SUB is not a Btrfs subvolume; run btrfs/migrate-claude-subvolume.zsh"
[[ -d $SNAPDIR ]] || die "$SNAPDIR missing"
[[ $(stat -f -c %T $SNAPDIR) == btrfs ]] || die "$SNAPDIR is not on Btrfs; refusing"
[[ ${SNAPDIR:A} != ${SUB:A} && ${SNAPDIR:A} != ${SUB:A}/* ]] || die "SNAPDIR must be outside $SUB"

# "closing" counts: at shutdown, sessions may already be closing.
state=$(loginctl show-user $U -p State --value 2>/dev/null || true)
if [[ $state != (active|online|closing) ]] && ! pgrep -u $U -x claude >/dev/null; then
  print "$U not logged in, skipping"
  exit 0
fi

take() {  # $1=kind $2=tag
  local s=$SNAPDIR/auto-$1-$2
  [[ -e $s ]] || btrfs subvolume snapshot -r $SUB $s >/dev/null
}

prune() {  # $1=kind $2=keep; tags sort by name in time order, oldest deleted first
  local -a snaps
  snaps=($SNAPDIR/auto-$1-*(N/on))
  (( ${#snaps} > $2 )) || return 0
  for s in ${snaps[1,-$2-1]}; do
    isvol $s && btrfs subvolume delete $s >/dev/null
  done
  return 0
}

if [[ $MODE == presleep ]]; then
  take presleep $(date +%Y-%m-%d_%H%M)
  prune presleep $KEEP_PRESLEEP
  exit 0
fi

take hourly  $(date +%Y-%m-%d_%H)
take daily   $(date +%Y-%m-%d)
take weekly  $(date +%G-W%V)
take monthly $(date +%Y-%m)

prune hourly  $KEEP_HOURLY
prune daily   $KEEP_DAILY
prune weekly  $KEEP_WEEKLY
prune monthly $KEEP_MONTHLY
