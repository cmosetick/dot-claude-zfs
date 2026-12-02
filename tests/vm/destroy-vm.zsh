#!/usr/bin/env zsh
# Removes the test VM, its seed ISO and both ZVOLs. Touches nothing else.
# Usage: HOSTPOOL=my-zpool zsh tests/vm/destroy-vm.zsh
set -u
: ${HOSTPOOL:?set HOSTPOOL to the host zpool that holds VM ZVOLs}
ZPARENT=${ZPARENT:-$HOSTPOOL/libvirt}
NAME=${NAME:-dczt-vm}
V=(virsh -c qemu:///system)

$V destroy $NAME >/dev/null 2>&1
$V undefine $NAME --nvram >/dev/null 2>&1 || $V undefine $NAME >/dev/null 2>&1
sudo rm -f /var/lib/libvirt/images/$NAME-seed.iso
for z in $ZPARENT/$NAME-data $ZPARENT/$NAME; do
  sudo zfs list $z >/dev/null 2>&1 && sudo zfs destroy -r $z && print "destroyed $z"
done
true
