use boot.x86.tables
use contracts.layout
use contracts.machine
use memory.guest

pure valid(data: Bytes) -> Bool {
  var sum = 0
  for octet in data { sum += octet }
  sum % 256 == 0
}

proc checked(ram: guest.Memory, address: Int, signature: Bytes) -> Result[Bytes, Error] {
  assert address >= layout.EBDA and address <= layout.SYSTEM_END - 36
  let header = guest.read(ram, address, 36)?
  assert header[..4] == signature
  let size = bytes.unpack_le(header, 4, offset: 4)?
  assert size >= 36 and size <= layout.SYSTEM_END - address
  let data = guest.read(ram, address, size)?
  assert valid(data)
  Ok(data)
}

tempdir dir {
  let ram = guest.allocate(dir, layout.KERNEL_MIN)?
  defer ram.map.close()?
  for count in [0, machine.MAX_VCPUS + 1] {
    assert tables.write_acpi(ram, count) is Err(_)
  }
  for count in [1, 2, 4, machine.MAX_VCPUS] {
    tables.write_acpi(ram, count)
    let root = guest.read(ram, 917504, 36)?
    assert root[..8] == b"RSD PTR " and valid(root[..20]) and valid(root)
    let xsdt = checked(ram, bytes.unpack_le(root, 8, offset: 24)?, b"XSDT")?
    assert xsdt.len() == 52
    let fadt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 36)?, b"FACP")?
    let dsdt = bytes.unpack_le(fadt, 4, offset: 40)?
    assert dsdt == bytes.unpack_le(fadt, 8, offset: 140)?
    let _ = checked(ram, dsdt, b"DSDT")?
    let madt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 44)?, b"APIC")?
    assert madt.len() == 56 + count * 8
    assert bytes.unpack_le(madt, 4, offset: 36)? == 4276092928
    assert madt[44..46] == b"\x01\x0c"
    assert bytes.unpack_le(madt, 4, offset: 48)? == 4273995776
    assert bytes.unpack_le(madt, 4, offset: 52)? == 0
    for cpu in range(count) {
      let at = 56 + cpu * 8
      assert madt[at..at + 8] == bytes.from_ints([0, 8, cpu, cpu, 1, 0, 0, 0])?
    }
  }
}
print "ACPI root, table checksums and processor entries passed"
