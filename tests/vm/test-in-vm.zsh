#!/usr/bin/zsh
# Runs inside the VM as root, driven by run-vm-test.zsh.
#   setup          tester-zpool on /dev/vdb, alice + bob, migrate both, install + enable units
#   snap           timer service run: alice (logged in over ssh) snapped, bob skipped
#   count U KIND   print the number of auto-KIND snapshots for user U
#   after-reboot   pool imported, dataset mounted on ~/.claude, units still enabled
set -u
setopt pipefail
ZP=tester-zpool
SRC=/opt/dczt
fails=0
ok()   { print "PASS  $1" }
bad()  { print "FAIL  $1"; (( fails++ )) }
is()   { [[ $2 == $3 ]] && ok "$1" || bad "$1 (got '$2', want '$3')" }
nsnap() { zfs list -H -t snapshot -o name -d 1 $ZP/home/$1/dot-claude 2>/dev/null | grep -c "@$2" || true }
done_() { print "== $fails failure(s)"; exit $(( fails > 0 )) }

case ${1:-} in
setup)
  zpool list $ZP >/dev/null 2>&1 && { print -u2 "$ZP exists; setup already ran"; exit 1 }
  zpool create -o ashift=12 -O mountpoint=none -O compression=lz4 $ZP /dev/vdb
  zfs create $ZP/home
  # The migration script uses sudo for zfs create and the mountpoint swap.
  print 'alice,bob ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/dczt-users
  chmod 440 /etc/sudoers.d/dczt-users
  for u in alice bob; do
    zfs create -o mountpoint=/home/$u $ZP/home/$u
    useradd -M -d /home/$u -s /usr/bin/zsh $u
    usermod -p '*' $u
    chown $u: /home/$u
    install -d -o $u -g $u -m 700 /home/$u/.ssh
    install -o $u -g $u -m 600 /home/tester/.ssh/authorized_keys /home/$u/.ssh/
    sudo -u $u -H zsh -c 'mkdir -p ~/.claude/projects/p1
      print "{\"user\":\"$USER\"}" > ~/.claude/projects/p1/s1.jsonl'
    sudo -u $u -H zsh -c "cd ~ && zsh $SRC/migrate-claude-dataset.zsh" >/dev/null 2>&1
    is "$u: migration exit" $? 0
    is "$u: mountpoint" "$(zfs get -H -o value mountpoint $ZP/home/$u/dot-claude)" /home/$u/.claude
  done
  install -m 755 $SRC/dot-claude-snap.zsh /usr/local/sbin/
  install -m 644 $SRC/systemd/* /etc/systemd/system/
  systemctl daemon-reload
  for u in alice bob; do
    systemctl enable --now dot-claude-snap@$u.timer dot-claude-snap-preshutdown@$u.service 2>/dev/null
    systemctl enable dot-claude-snap-presleep@$u.service 2>/dev/null
    is "$u: timer active" "$(systemctl is-active dot-claude-snap@$u.timer)" active
    is "$u: preshutdown active" "$(systemctl is-active dot-claude-snap-preshutdown@$u.service)" active
    is "$u: presleep enabled" "$(systemctl is-enabled dot-claude-snap-presleep@$u.service)" enabled
  done
  done_ ;;
snap)
  st=$(loginctl show-user alice -p State --value 2>/dev/null)
  [[ $st == (active|online) ]] && ok "alice: logind state $st" || bad "alice: logind state '$st'"
  is "bob: no session" "$(loginctl show-user bob -p State --value 2>/dev/null)" ""
  systemctl start dot-claude-snap@alice.service dot-claude-snap@bob.service
  for k in hourly daily weekly monthly; do is "alice: $k via systemd" "$(nsnap alice auto-$k-)" 1; done
  is "bob: no auto snaps" "$(nsnap bob auto-)" 0
  journalctl -q -u dot-claude-snap@bob.service | grep -q 'not logged in, skipping' \
    && ok "bob: skip logged to journal" || bad "bob: skip logged to journal"
  done_ ;;
count) nsnap $2 auto-$3- ;;
after-reboot)
  is "pool imported" "$(zpool list -H -o health $ZP 2>/dev/null)" ONLINE
  for u in alice bob; do
    is "$u: dataset mounted" "$(zfs get -H -o value mounted $ZP/home/$u/dot-claude)" yes
    is "$u: content visible" "$(cat /home/$u/.claude/projects/p1/s1.jsonl 2>/dev/null)" "{\"user\":\"$u\"}"
    is "$u: timer active" "$(systemctl is-active dot-claude-snap@$u.timer)" active
    is "$u: preshutdown re-armed" "$(systemctl is-active dot-claude-snap-preshutdown@$u.service)" active
  done
  done_ ;;
*) print -u2 "usage: $0 setup|snap|count USER KIND|after-reboot"; exit 2 ;;
esac
