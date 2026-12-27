#!/bin/sh
# Runs a program in a root directory of its own, as bubblewrap does, but does not
# set no_new_privs: bare.sh DIR [SOURCE TARGET]... -- PROGRAM... It needs a new
# user namespace with its capabilities and new mount and PID namespaces.
set -eu
dir=$1
shift
root=$dir/root
mkdir -p "$root"
mount -t tmpfs none "$root"
cd "$root"
mkdir -p proc dev/shm work
mount -t proc none proc
touch dev/kvm
mount --bind /dev/kvm dev/kvm
mount --bind "$dir" work
while [ "$1" != -- ]; do
  mkdir -p ".${2%/*}"
  if [ -d "$1" ]; then mkdir -p ".$2"; else touch ".$2"; fi
  mount --bind "$1" ".$2"
  shift 2
done
shift
exec chroot "$root" sh -c 'cd /work && exec setpriv --ambient-caps=-all --inh-caps=-all "$@"' sh "$@"
