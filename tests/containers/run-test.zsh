#!/usr/bin/env zsh
# Host-side runner: builds the test image, then runs test-in-container.zsh in a
# privileged rootful container against a throwaway file-backed pool.
#
# ZFS lives in the host kernel, so the test pool is a real (temporary) pool on
# this host. It has a random dczt-* name, a sparse file under /var/tmp as its
# only vdev, and is destroyed on exit. Existing pools are never touched.
#
# Usage: zsh tests/containers/run-test.zsh
#   IMAGE=docker.io/library/ubuntu:26.04 zsh tests/containers/run-test.zsh
#   FORCE=1 ...   run even if container ZFS userland != host kernel module
set -eu
setopt pipefail

HERE=${0:A:h}
REPO=${HERE:h:h}
IMAGE=${IMAGE:-docker.io/library/ubuntu:24.04}
TAG=localhost/dot-claude-zfs-test:${${IMAGE:t}/:/-}
P=(sudo env PATH=/home/linuxbrew/.linuxbrew/bin:/usr/sbin:/usr/bin:/sbin:/bin podman)

print "== build $TAG from $IMAGE"
# --network host: rootful bridge networking can't reach a host resolver on
# 127.0.0.x (systemd-resolved, local DNS), so apt fails without it.
$P build -q --network host --jobs 1 --cpuset-cpus 0-3 --memory 4g --build-arg IMAGE=$IMAGE \
  -t $TAG -f $HERE/Containerfile $HERE >/dev/null

# Userland must match the host kernel module (major.minor), or results mean nothing.
kmod=$(</sys/module/zfs/version)
user=$($P run --rm $TAG dpkg-query -W -f '${Version}' zfsutils-linux)
[[ $kmod =~ '^([0-9]+\.[0-9]+)' ]] && km=$match[1]
[[ $user =~ '^([0-9]+\.[0-9]+)' ]] && um=$match[1]
print "== ZFS kernel module $kmod, container userland $user"
if [[ $km != $um ]]; then
  if [[ ${FORCE:-0} != 1 ]]; then
    print -u2 "Version mismatch ($um userland vs $km kernel). Use a matching IMAGE, or FORCE=1."
    exit 3
  fi
  print "== FORCE=1: running despite mismatch, failures may come from it"
fi

WORK=$(sudo mktemp -d /var/tmp/dczt-XXXXXX)
POOL=dczt-${WORK##*-}
cleanup() {
  sudo zpool list $POOL >/dev/null 2>&1 && sudo zpool destroy -f $POOL
  sudo rm -rf $WORK
  sudo zpool list $POOL >/dev/null 2>&1 && print -u2 "WARNING: $POOL still imported" || true
}
trap cleanup EXIT
print "== test pool $POOL (if ever left behind: sudo zpool destroy -f $POOL && sudo rm -rf $WORK)"

$P run --rm --privileged --network none --cpus 2 --memory 512m \
  -e POOL=$POOL -e WORK=$WORK -v $REPO:/src:ro -v $WORK:$WORK \
  $TAG zsh /src/tests/containers/test-in-container.zsh
