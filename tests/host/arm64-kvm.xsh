use contracts.errors
use host.kvm_arm64
use memory.guest

# General registers are the 4-byte slots of struct kvm_regs: X<index> is slot
# 2*index, and the named registers follow the general registers.
assert kvm_arm64.x_register(0)? == kvm_arm64.X0
assert kvm_arm64.x_register(1)? == kvm_arm64.X0 + 2
assert kvm_arm64.x_register(30)? == kvm_arm64.X0 + 60
assert kvm_arm64.x_register(-1) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.x_register(31) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.PC == kvm_arm64.X0 + 64
assert kvm_arm64.PSTATE == kvm_arm64.X0 + 66
assert kvm_arm64.SP_EL1 == kvm_arm64.X0 + 68
assert kvm_arm64.ELR_EL1 == kvm_arm64.X0 + 70

# System registers are named by their (op0, op1, CRn, CRm, op2) encoding.
assert kvm_arm64.sysreg(3, 0, 0, 0, 5)? == kvm_arm64.MPIDR_EL1
assert kvm_arm64.sysreg(3, 0, 1, 0, 0)? == kvm_arm64.SCTLR_EL1
assert kvm_arm64.sysreg(3, 0, 13, 0, 4)? == kvm_arm64.TPIDR_EL1
assert kvm_arm64.sysreg(3, 0, 0, 0, 0)? == kvm_arm64.MIDR_EL1
assert kvm_arm64.sysreg(3, 0, 0, 7, 4)? == kvm_arm64.ID_AA64MMFR4_EL1
assert kvm_arm64.sysreg(3, 3, 14, 0, 0)? == kvm_arm64.CNTFRQ_EL0
assert kvm_arm64.sysreg(3, 3, 14, 0, 2)? == kvm_arm64.CNTVCT_EL0
assert kvm_arm64.sysreg(3, 3, 14, 3, 0)? == kvm_arm64.CNTV_TVAL_EL0
assert kvm_arm64.sysreg(3, 3, 14, 3, 1)? == kvm_arm64.CNTV_CTL_EL0
assert kvm_arm64.sysreg(3, 3, 14, 3, 2)? == kvm_arm64.CNTV_CVAL_EL0
assert kvm_arm64.sysreg(4, 0, 0, 0, 0) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.sysreg(3, 8, 0, 0, 0) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.sysreg(3, 0, 16, 0, 0) is Err(errors.VmmError.Invalid {..})

# kvm_vcpu_init: the target, then the feature bits of features[0], then zeros.
let init = kvm_arm64.vcpu_init(5, [kvm_arm64.FEATURE_PSCI_0_2])?
assert init.len() == 32
assert bytes.unpack_le(init, 4, offset: 0)? == 5
assert bytes.unpack_le(init, 4, offset: 4)? == 4
assert init[8..] == bytes.zero(24)?
assert kvm_arm64.vcpu_init(5, [0, 32]) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.vcpu_init(4294967296, []) is Err(errors.VmmError.Invalid {..})
assert kvm_arm64.preferred_target(init)? == 5
assert kvm_arm64.preferred_target(bytes.zero(31)?) is Err(errors.VmmError.Invalid {..})

# kvm_create_device: the type, then the descriptor the kernel writes at offset 4.
let request = kvm_arm64.create_device(kvm_arm64.DEVICE_VGIC_V3)?
assert request.len() == 12
assert bytes.unpack_le(request, 4, offset: 0)? == 7
assert request[4..] == bytes.zero(8)?
let reply = bytes.with_bytes(request, 4, bytes.pack_le(11, 4)?) ?? request
assert kvm_arm64.created_device(reply)? == 11
assert kvm_arm64.created_device(bytes.zero(11)?) is Err(errors.VmmError.Invalid {..})

# The interface check refuses each missing capability.
assert kvm_arm64.require_interface(12, 1, 1, 1, 1, 1, 40, 12288) is Ok(_)
assert kvm_arm64.require_interface(11, 1, 1, 1, 1, 1, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 0, 1, 1, 1, 1, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 0, 1, 1, 1, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 0, 1, 1, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 1, 0, 1, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 1, 1, 0, 40, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 1, 1, 1, 31, 12288) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 1, 1, 1, 40, 0) is Err(errors.VmmError.Unsupported {..})
assert kvm_arm64.require_interface(12, 1, 1, 1, 1, 1, 40, 4097) is Err(errors.VmmError.Unsupported {..})

# The exit the kernel writes into struct kvm_run: exit_reason at offset 8, the
# payload at offset 32, immediate_exit at offset 1.
pure page_with(reason: Int, payload: Bytes) -> Result[Bytes, Error] {
  let base = bytes.zero(64)?
  let marked = bytes.with_le(base, reason, 4, offset: 8) ?? base
  Ok(bytes.with_bytes(marked, 32, payload) ?? marked)
}

pure mmio(address: Int, width: Int, data: Bytes, write: Bool) -> Result[Bytes, Error] {
  var payload = bytes.zero(24)?
  payload = bytes.with_le(payload, address, 8, offset: 0) ?? payload
  if !data.is_empty() { payload = bytes.with_bytes(payload, 8, data) ?? payload }
  payload = bytes.with_le(payload, width, 4, offset: 16) ?? payload
  if write { payload = bytes.with_le(payload, 1, 1, offset: 20) ?? payload }
  Ok(payload)
}

proc decoded(ram: guest.Memory, page: Bytes) -> Result[kvm_arm64.Exit, Error] {
  ram.map.write_at(0, page)?
  kvm_arm64.decode(ram.map)
}

proc check_exits(ram: guest.Memory) -> Result[Unit, Error] {
  match decoded(ram, page_with(6, mmio(1073750016, 4, b"", false)?)?)? {
    kvm_arm64.MemoryRead(access) => {
      assert access.address == 1073750016 and access.width == 4 and access.data == b""
    }
    else => { fail "expected a memory read exit" }
  }
  match decoded(ram, page_with(6, mmio(3221229568, 1, b"A", true)?)?)? {
    kvm_arm64.MemoryWrite(access) => {
      assert access.address == 3221229568 and access.width == 1 and access.data == b"A"
    }
    else => { fail "expected a memory write exit" }
  }
  match decoded(ram, page_with(6, mmio(1073750016, 8, bytes.from_ints([1, 2, 3, 4, 5, 6, 7, 8])?, true)?)?)? {
    kvm_arm64.MemoryWrite(access) => {
      assert access.width == 8 and access.data == bytes.from_ints([1, 2, 3, 4, 5, 6, 7, 8])?
    }
    else => { fail "expected an eight-byte memory write exit" }
  }
  assert decoded(ram, page_with(6, mmio(1073750016, 0, b"", false)?)?) is Err(errors.VmmError.Host {..})
  assert decoded(ram, page_with(6, mmio(1073750016, 16, b"", false)?)?) is Err(errors.VmmError.Host {..})
  match decoded(ram, page_with(24, bytes.pack_le(1, 4)?)?)? {
    kvm_arm64.Shutdown => {}
    else => { fail "expected PSCI SYSTEM_OFF to end the machine" }
  }
  match decoded(ram, page_with(24, bytes.pack_le(2, 4)?)?)? {
    kvm_arm64.Shutdown => {}
    else => { fail "expected PSCI SYSTEM_RESET to end the machine" }
  }
  match decoded(ram, page_with(24, bytes.pack_le(3, 4)?)?)? {
    kvm_arm64.Failed(reason) => { assert "system event 3" == reason }
    else => { fail "expected an unsupported system event to fail" }
  }
  match decoded(ram, page_with(8, bytes.zero(8)?)?)? {
    kvm_arm64.Shutdown => {}
    else => { fail "expected KVM_EXIT_SHUTDOWN to end the machine" }
  }
  match decoded(ram, page_with(9, bytes.pack_le(5, 8)?)?)? {
    kvm_arm64.Failed(reason) => { assert reason.starts_with("entry failed: ") }
    else => { fail "expected KVM_EXIT_FAIL_ENTRY to fail" }
  }
  match decoded(ram, page_with(17, bytes.from_ints([1, 2, 3, 4, 5, 6, 7, 8])?)?)? {
    kvm_arm64.Failed(reason) => { assert reason.starts_with("KVM internal error: ") }
    else => { fail "expected KVM_EXIT_INTERNAL_ERROR to fail" }
  }
  match decoded(ram, page_with(28, bytes.from_ints([1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0])?)?)? {
    kvm_arm64.Failed(reason) => { assert reason.starts_with("unhandled guest access: ") }
    else => { fail "expected KVM_EXIT_ARM_NISV to fail" }
  }
  match decoded(ram, page_with(99, bytes.zero(8)?)?)? {
    kvm_arm64.Failed(reason) => { assert reason == "exit reason 99" }
    else => { fail "expected an unknown exit reason to fail" }
  }
  Ok(())
}


# The nested runner unpacks an EFI zboot kernel: "MZ" at 0, "zimg" at 4, the
# payload offset at 8 and size at 12 (relative to the file), 8 reserved bytes
# at 16, the compression name at 24; the gzip stream starts at the offset.
tempdir boot {
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let image = bytes.concat([b"ARM\x64", bytes.from_ints([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])?])
  let packed = compression.compress(image, .Gzip)?
  let place = 64
  var header = bytes.concat([b"MZzimg", bytes.pack_le(place, 4)?, bytes.pack_le(packed.len(), 4)?, bytes.zero(8)?, b"gzip", bytes.zero(4)?])
  header = bytes.concat([header, bytes.zero(place - header.len())?])
  let source = boot / "kernel.zboot"
  let out = boot / "kernel.image"
  source.write(bytes.concat([header, packed]))
  let runtime = applet.current_exe()?
  let script = (root / "dev/xvmm-nested.xsh").display()
  let command = process.command_argv(runtime, [runtime.display(), script, "kernel", source.display(), out.display()], env: {XSH_MODULE_PATH: f"{root}/src:{root}", PATH: "/usr/bin:/bin"})
  let done = process.capture(command)?
  assert done.status.ok
  assert out.read_bytes()? == image
}

tempdir dir {
  let ram = guest.allocate_ranges(dir, 4096, [guest.Range(start: 0, length: 4096, offset: 0)])?
  defer guest.release(ram)?
  check_exits(ram)?
}
print "arm64 KVM register ids, arm64 ioctl structures and exit decode passed"
