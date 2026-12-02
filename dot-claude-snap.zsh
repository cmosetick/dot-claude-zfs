#!/usr/bin/zsh
# Rotating ZFS snapshots of one user's ~/.claude dataset.
# Usage: dot-claude-snap.zsh <user> [presleep]
# Called by the dot-claude-snap*@<user> systemd units.
#
# Dataset: <dataset mounted at the user's home>/dot-claude, or DS= in the
# optional /etc/dot-claude-zfs/<user>.conf (also KEEP_* overrides).
# DS= is required when the home is not its own dataset.
# Idempotent: each tag is taken at most once per hour/day/ISO week/month,
# so missed runs (laptop asleep) are caught up on the next run.
# Users who are not logged in and have no claude process are skipped, so
# their hourly slots are not filled with identical snapshots.
# Install: /usr/local/sbin/dot-claude-snap.zsh (root, 755)
set -eu
setopt pipefail

U=${1:?usage: dot-claude-snap.zsh <user> [presleep]}
MODE=${2:-}
H=$(getent passwd $U | cut -d: -f6)
[[ -n $H ]] || { print -u2 "unknown user: $U"; exit 1; }

# Default only when the home is itself a dataset mountpoint (see README).
if [[ -z ${DS:-} ]]; then
  read -r parent mp <<< "$(zfs list -H -o name,mountpoint $H 2>/dev/null)" || true
  if [[ -z ${mp:-} || $mp != $H ]]; then
    print -u2 "$H is not its own ZFS dataset; set DS= in /etc/dot-claude-zfs/$U.conf"
    exit 1
  fi
  DS=$parent/dot-claude
fi
KEEP_HOURLY=${KEEP_HOURLY:-24}
KEEP_DAILY=${KEEP_DAILY:-14}
KEEP_WEEKLY=${KEEP_WEEKLY:-8}
KEEP_MONTHLY=${KEEP_MONTHLY:-12}
KEEP_PRESLEEP=${KEEP_PRESLEEP:-14}

zfs list $DS >/dev/null

# "closing" counts: at shutdown, sessions may already be closing.
state=$(loginctl show-user $U -p State --value 2>/dev/null || true)
if [[ $state != (active|online|closing) ]] && ! pgrep -u $U -x claude >/dev/null; then
  print "$U not logged in, skipping"
  exit 0
fi

take() {  # $1=kind $2=tag
  local s=$DS@auto-$1-$2
  zfs list -t snapshot $s >/dev/null 2>&1 || zfs snapshot $s
}

prune() {  # $1=kind $2=keep (oldest destroyed first)
  local -a snaps
  snaps=(${(f)"$(zfs list -H -t snapshot -o name -s creation -d 1 $DS | grep "@auto-$1-" || true)"})
  (( ${#snaps} > $2 )) || return 0
  for s in ${snaps[1,-$2-1]}; do zfs destroy $s; done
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
