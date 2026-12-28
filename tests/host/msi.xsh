use host.kvm

let vm = kvm.add_vcpu(kvm.create()?)?
defer kvm.destroy(vm)?
let destination = 4276092928
for address in [destination, -9223372036854775807 - 1 + destination] {
  kvm.signal(vm, address, 64)?
}
print "MSI address encoding passed"
