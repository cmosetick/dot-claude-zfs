#!/usr/bin/zsh
# Runs inside the test container as root (started by run-test.zsh).
# Layout: $POOL/home/alice and $POOL/home/bob are their own datasets;
# carol's home is a plain dir inside the shared dataset $POOL/shared.
set -u
setopt pipefail
: ${POOL:?} ${WORK:?}
SRC=/src
fails=0

ok()   { print "PASS  $1" }
bad()  { print "FAIL  $1"; (( fails++ )) }
is()   { [[ $2 == $3 ]] && ok "$1" || bad "$1 (got '$2', want '$3')" }
nsnap() { zfs list -H -t snapshot -o name -d 1 $1 2>/dev/null | grep -c "@$2" || true }

cleanup() { pkill -x claude 2>/dev/null; zpool destroy -f $POOL 2>/dev/null; true }
trap cleanup EXIT

print "== setup"
truncate -s 256M $WORK/vdev
zpool create -o cachefile=none -O mountpoint=none -O compression=on $POOL $WORK/vdev \
  || { print "zpool create failed"; exit 2 }
zfs create $POOL/home
zfs create -o mountpoint=/zt/home/alice $POOL/home/alice
zfs create -o mountpoint=/zt/home/bob   $POOL/home/bob
zfs create -o mountpoint=/zt/shared     $POOL/shared
mkdir -p /zt/shared/carol
for u h in alice /zt/home/alice bob /zt/home/bob carol /zt/shared/carol; do
  useradd -M -d $h -s /usr/bin/zsh $u && chown $u: $h
done
print 'ALL ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/test

old=$(date -d 2026-10-01 +%s)
for u in alice bob carol; do
  sudo -u $u -H zsh -c 'mkdir -p ~/.claude/projects/p1
    print "{\"user\":\"$USER\"}" > ~/.claude/projects/p1/s1.jsonl
    touch -d 2026-10-01 ~/.claude/projects/p1/s1.jsonl'
done

print "== migrate"
for u in alice bob; do
  A=$POOL/home/$u/dot-claude
  sudo -u $u -H zsh -c "cd ~ && zsh $SRC/migrate-claude-dataset.zsh" >/dev/null 2>&1
  is "$u: migration exit"   $? 0
  is "$u: mountpoint"       "$(zfs get -H -o value mountpoint $A)" /zt/home/$u/.claude
  is "$u: mounted"          "$(zfs get -H -o value mounted $A)" yes
  is "$u: content kept"     "$(cat /zt/home/$u/.claude/projects/p1/s1.jsonl)" "{\"user\":\"$u\"}"
  is "$u: mtime kept"       "$(stat -c %Y /zt/home/$u/.claude/projects/p1/s1.jsonl)" $old
  is "$u: migrated snap"    "$(nsnap $A migrated-)" 1
  [[ -d /zt/home/$u/.claude.pre-zfs ]] && ok "$u: old copy kept" || bad "$u: old copy kept"
done

out=$(sudo -u carol -H zsh -c "cd ~ && zsh $SRC/migrate-claude-dataset.zsh" 2>&1); rc=$?
[[ $rc != 0 && $out == *"not its own ZFS dataset"* ]] && ok "carol: migration refused (shared home)" \
  || bad "carol: migration refused (rc=$rc: $out)"
zfs list $POOL/shared/dot-claude >/dev/null 2>&1 && bad "carol: no dataset created" || ok "carol: no dataset created"

print "== snapshots"
A=$POOL/home/alice/dot-claude
B=$POOL/home/bob/dot-claude
# Older hourly snaps to exercise pruning (KEEP_HOURLY=3 below).
for i in 1 2 3 4 5; do zfs snapshot $A@auto-hourly-2000-01-01_0$i; done

# alice "logged in": a process named claude runs as her. bob has none.
# A script, not a copied binary: multicall coreutils (Rust, Ubuntu 26.04+)
# refuse to run under an unknown name. Process name stays "claude".
print '#!/bin/sh\nwhile :; do sleep 1; done' > /usr/local/bin/claude
chmod 755 /usr/local/bin/claude
sudo -u alice /usr/local/bin/claude &
sleep 1
pgrep -u alice -x claude >/dev/null && ok "alice: fake claude running" || bad "alice: fake claude running"

out=$(KEEP_HOURLY=3 zsh $SRC/dot-claude-snap.zsh alice 2>&1)
is "alice: snap exit" $? 0
[[ $out != *"skipping"* ]] && ok "alice: not skipped" || bad "alice: not skipped ($out)"
for k in daily weekly monthly; do is "alice: $k taken" "$(nsnap $A auto-$k-)" 1; done
is "alice: hourly pruned to 3"     "$(nsnap $A auto-hourly-)" 3
is "alice: current hour kept"      "$(nsnap $A auto-hourly-$(date +%Y-%m-%d_%H))" 1
is "alice: oldest hourly pruned"   "$(nsnap $A auto-hourly-2000-01-01_01)" 0

before=$(nsnap $A auto-)
KEEP_HOURLY=3 zsh $SRC/dot-claude-snap.zsh alice >/dev/null
is "alice: rerun is a no-op"       "$(nsnap $A auto-)" $before
zsh $SRC/dot-claude-snap.zsh alice presleep >/dev/null
is "alice: presleep taken"         "$(nsnap $A auto-presleep-)" 1

out=$(zsh $SRC/dot-claude-snap.zsh bob 2>&1)
is "bob: skip exit" $? 0
[[ $out == *"not logged in, skipping"* ]] && ok "bob: skipped (not logged in)" || bad "bob: skipped ($out)"
is "bob: no auto snaps"            "$(nsnap $B auto-)" 0
is "bob: migrated snap untouched"  "$(nsnap $B migrated-)" 1
is "alice: none of bob's names"    "$(zfs list -H -t snapshot -o name -d 1 $A | grep -vc "^$A@")" 0

out=$(zsh $SRC/dot-claude-snap.zsh carol 2>&1); rc=$?
[[ $rc != 0 && $out == *"set DS="* ]] && ok "carol: snap refused without DS" || bad "carol: snap refused ($rc: $out)"

print "== $fails failure(s)"
(( fails == 0 ))
