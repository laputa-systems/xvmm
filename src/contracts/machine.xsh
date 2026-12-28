##! The configuration of one virtual machine, after validation.

## What a machine boots.
export type BootSource = {kernel: Path, initrd: Path? = null, arguments: Str = DEFAULT_ARGUMENTS}

## A block device and the host file behind it.
export type Drive = {
  id: Str,
  path: Path,
  root: Bool,
  read_only: Bool = false,
  partuuid: Str? = null,
  writeback: Bool = false,
}

## A network device on an existing TAP interface.
export type NetworkInterface = {id: Str, tap: Str, mac: Bytes?}

## A vsock device and the Unix socket that host programs connect to.
export type Vsock = {guest_cid: Int, path: Path}

## memory is in bytes. smt is only reported back: a guest never sees
## threads that share a core.
export type Machine = {
  vcpus: Int = 1,
  smt: Bool = false,
  memory: Int = 134217728,
  track_dirty_pages: Bool = false,
  boot: BootSource? = null,
  drives: List[Drive] = [],
  interfaces: List[NetworkInterface] = [],
  vsock: Vsock? = null,
  pci: Bool = false,
}

## Default arguments.
export const DEFAULT_ARGUMENTS = "reboot=k panic=1 nomodule 8250.nr_uarts=0 i8042.noaux i8042.nomux i8042.dumbkbd swiotlb=noforce"
## Bytes in the unit of memory sizes.
export const MEBIBYTE = 1048576
## Max vcpus.
export const MAX_VCPUS = 32
