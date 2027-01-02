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

pure sleep_registers(fadt: Bytes) -> Bool {
  var checked = true
  for pair in [[244, layout.SLEEP_CONTROL_PORT], [256, layout.SLEEP_STATUS_PORT]] {
    let at = pair[0]
    let port = pair[1]
    checked = checked and fadt[at..at + 4] == b"\x01\x10\x00\x02" and bytes.unpack_le(fadt, 8, offset: at + 4)? == port
  }
  checked
}

tempdir dir {
  let ram = guest.allocate(dir, layout.KERNEL_MIN)?
  defer ram.map.close()?
  for count in [0, machine.MAX_VCPUS + 1] {
    assert tables.write_acpi(ram, count, true) is Err(_)
  }
  for count in [1, 2, 4, machine.MAX_VCPUS] {
    tables.write_acpi(ram, count, true)
    let root = guest.read(ram, 917504, 36)?
    assert root[..8] == b"RSD PTR " and valid(root[..20]) and valid(root)
    let xsdt = checked(ram, bytes.unpack_le(root, 8, offset: 24)?, b"XSDT")?
    assert xsdt.len() == 60
    let fadt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 36)?, b"FACP")?
    let dsdt = bytes.unpack_le(fadt, 4, offset: 40)?
    assert dsdt == bytes.unpack_le(fadt, 8, offset: 140)?
    let dsdt_data = checked(ram, dsdt, b"DSDT")?
    assert dsdt_data.find(b"PC00") != null
    assert dsdt_data.find(b"\x08_S5_\x12\x04\x02\x00\x00") != null
    assert sleep_registers(fadt)
    let madt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 44)?, b"APIC")?
    let mcfg = checked(ram, bytes.unpack_le(xsdt, 8, offset: 52)?, b"MCFG")?
    assert mcfg.len() == 60 and bytes.unpack_le(mcfg, 4, offset: 36)? == 0
    assert bytes.unpack_le(mcfg, 8, offset: 44)? == layout.PCI_CONFIG
    assert mcfg[52..56] == b"\x00\x00\x00\x00" and mcfg[56..60] == b"\x00\x00\x00\x00"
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
  guest.write(ram, layout.EBDA, bytes.zero(layout.SYSTEM_END + 36 - layout.EBDA)?)
  tables.write_acpi(ram, 2, false)
  let root = guest.read(ram, 917504, 36)?
  assert root[..8] == b"RSD PTR " and valid(root[..20]) and valid(root)
  let xsdt = checked(ram, bytes.unpack_le(root, 8, offset: 24)?, b"XSDT")?
  assert xsdt.len() == 52
  let fadt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 36)?, b"FACP")?
  let dsdt = checked(ram, bytes.unpack_le(fadt, 4, offset: 40)?, b"DSDT")?
  assert dsdt.find(b"PC00") == null
  assert dsdt.find(b"\x08_S5_\x12\x04\x02\x00\x00") != null
  assert sleep_registers(fadt)
  let madt = checked(ram, bytes.unpack_le(xsdt, 8, offset: 44)?, b"APIC")?
  assert madt.len() == 56 + 2 * 8
  let area = guest.read(ram, layout.EBDA, layout.SYSTEM_END + 36 - layout.EBDA)?
  assert area.find(b"MCFG") == null
}
print "ACPI root, table checksums and processor entries passed"
