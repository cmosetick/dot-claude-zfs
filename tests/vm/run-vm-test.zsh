#!/usr/bin/env zsh
# Host-side driver for the VM made by create-vm.zsh. Run once per fresh VM.
# Covers what the container test cannot: systemd running the units, a real
# logind session (ssh as alice), a real suspend/resume and a real reboot.
#
# Usage: zsh tests/vm/run-vm-test.zsh        (NAME=dczt-vm)
set -u
setopt pipefail

NAME=${NAME:-dczt-vm}
HERE=${0:A:h}
REPO=${HERE:h:h}
C=$HERE/.cache
V=(virsh -c qemu:///system)
KH=$C/known_hosts
fails=0
ok()  { print "PASS  $1" }
bad() { print "FAIL  $1"; (( fails++ )) }

ip_of() { $V domifaddr $NAME --source lease 2>/dev/null | awk '/ipv4/ {sub("/.*","",$4); print $4; exit}' }
s()  { ssh -q -i $C/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=accept-new \
           -o ConnectTimeout=5 -o BatchMode=yes "$@" }
t()  { s tester@$IP "$@" }
wait_ssh() {
  local i
  for i in {1..60}; do
    IP=$(ip_of)
    [[ -n $IP ]] && t 'cloud-init status --wait >/dev/null 2>&1; true' && return 0
    sleep 5
  done
  print -u2 "$NAME: no ssh after 5 min"; exit 1
}
alice_on()  { s -f -N -o ControlMaster=yes -o ControlPath=$C/alice.sock alice@$IP }
alice_off() { ssh -q -o ControlPath=$C/alice.sock -O exit x 2>/dev/null; true }
count() { t sudo zsh /opt/dczt/tests/vm/test-in-vm.zsh count $1 $2 }
trap alice_off EXIT

print "== wait for $NAME"
wait_ssh
print "== guest: $(t '. /etc/os-release; echo $PRETTY_NAME, zfs $(cat /sys/module/zfs/version)')"

print "== push repo"
tar -C $REPO --exclude=.git --exclude=tests/vm/.cache -cf - . | t 'sudo rm -rf /opt/dczt && sudo mkdir -p /opt/dczt && sudo tar -C /opt/dczt -xf -'

print "== setup"
t sudo zsh /opt/dczt/tests/vm/test-in-vm.zsh setup || (( fails++ ))

print "== snap (alice logged in over ssh, bob not)"
alice_on
t sudo zsh /opt/dczt/tests/vm/test-in-vm.zsh snap || (( fails++ ))

# presleep snaps are named to the minute; keep events in different minutes.
print "== real suspend/resume (alice still logged in)"
p0=$(count alice presleep); b0=$(count bob presleep)
sleep 61
$V dompmsuspend $NAME mem >/dev/null && sleep 10 && $V dompmwakeup $NAME >/dev/null \
  || bad "suspend via guest agent"
sleep 5; wait_ssh
[[ $(count alice presleep) == $(( p0 + 1 )) ]] && ok "alice: presleep snap on suspend" \
  || bad "alice: presleep snap on suspend ($p0 -> $(count alice presleep))"
[[ $(count bob presleep) == $b0 ]] && ok "bob: skipped on suspend" || bad "bob: skipped on suspend"

print "== real reboot (alice still logged in)"
p1=$(count alice presleep)
sleep 61
t 'sudo systemctl reboot' ; alice_off
sleep 20; wait_ssh
t sudo zsh /opt/dczt/tests/vm/test-in-vm.zsh after-reboot || (( fails++ ))
[[ $(count alice presleep) == $(( p1 + 1 )) ]] && ok "alice: presleep snap on shutdown" \
  || bad "alice: presleep snap on shutdown ($p1 -> $(count alice presleep))"

print "== host side: $fails failing step(s)"
(( fails == 0 ))
