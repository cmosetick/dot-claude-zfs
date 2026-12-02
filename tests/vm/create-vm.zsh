#!/usr/bin/env zsh
# Creates an Ubuntu 26.04 test VM on thin-provisioned ZVOLs:
#   $ZPARENT/$NAME       20G OS disk (cloud image written raw)
#   $ZPARENT/$NAME-data   2G disk the guest turns into tester-zpool
# Cloud image goes to IMG_DIR (outside the repo); ssh key and seed ISO live in
# tests/vm/.cache (gitignored).
#
# Usage: HOSTPOOL=my-zpool zsh tests/vm/create-vm.zsh
#   ZPARENT=my-zpool/libvirt (default $HOSTPOOL/libvirt), NAME=dczt-vm
#   IMG_DIR=... (default ~/Downloads/ISO/Ubuntu/26.04)
set -eu
setopt pipefail

: ${HOSTPOOL:?set HOSTPOOL to the host zpool that holds VM ZVOLs}
ZPARENT=${ZPARENT:-$HOSTPOOL/libvirt}
NAME=${NAME:-dczt-vm}
HERE=${0:A:h}
C=$HERE/.cache
V=(virsh -c qemu:///system)
IMG_URL=https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img
SUMS_URL=${IMG_URL:h}/SHA256SUMS
IMG_DIR=${IMG_DIR:-$HOME/Downloads/ISO/Ubuntu/26.04}
IMG=$IMG_DIR/${IMG_URL:t}

$V dominfo $NAME >/dev/null 2>&1 && { print -u2 "$NAME already defined; run destroy-vm.zsh first"; exit 1 }
sudo zfs list $ZPARENT >/dev/null || { print -u2 "$ZPARENT does not exist"; exit 1 }
mkdir -p $C $IMG_DIR

print "== cloud image"
want=$(curl -fsSL $SUMS_URL | awk -v f="*${IMG:t}" '$2 == f {print $1}')
[[ -n $want ]] || { print -u2 "no checksum for ${IMG:t}"; exit 1 }
if [[ ! -f $IMG ]] || [[ $(sha256sum $IMG | cut -d' ' -f1) != $want ]]; then
  curl -fL -o $IMG.part $IMG_URL && mv $IMG.part $IMG
fi
[[ $(sha256sum $IMG | cut -d' ' -f1) == $want ]] || { print -u2 "sha256 mismatch"; exit 1 }

print "== ssh key + seed"
[[ -f $C/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N '' -C dczt-tester -f $C/id_ed25519
ud=$(<$HERE/user-data.in)
ud=${ud//@NAME@/$NAME}
ud=${ud//@PUBKEY@/$(<$C/id_ed25519.pub)}
print -r -- $ud > $C/user-data
print -r -- "instance-id: $NAME-$(date +%s)
local-hostname: $NAME" > $C/meta-data
SEED=/var/lib/libvirt/images/$NAME-seed.iso
genisoimage -quiet -output $C/seed.iso -volid cidata -joliet -rock $C/user-data $C/meta-data
sudo install -m 644 $C/seed.iso $SEED

print "== ZVOLs under $ZPARENT"
sudo zfs create -s -V 20G -o volblocksize=16K -o compression=lz4 $ZPARENT/$NAME
sudo zfs create -s -V 2G  -o volblocksize=16K -o compression=lz4 $ZPARENT/$NAME-data
udevadm settle
sudo qemu-img convert -p -f qcow2 -O raw -t none $IMG /dev/zvol/$ZPARENT/$NAME

print "== define + start"
x=$(<$HERE/vm.xml.in)
x=${x//@NAME@/$NAME}
x=${x//@ZVOL@//dev/zvol/$ZPARENT/$NAME}
x=${x//@DATA@//dev/zvol/$ZPARENT/$NAME-data}
x=${x//@SEED@/$SEED}
print -r -- $x > $C/$NAME.xml
$V define $C/$NAME.xml >/dev/null
$V start $NAME >/dev/null
print "== $NAME started; first boot installs packages (a few minutes). Next: zsh tests/vm/run-vm-test.zsh"
