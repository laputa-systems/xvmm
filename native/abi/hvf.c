#include <Hypervisor/Hypervisor.h>
#include <inttypes.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

#define HV(call) do { hv_return_t rc = (call); if (rc != HV_SUCCESS) { \
    fprintf(stderr, "%s failed: %x\n", #call, (unsigned)rc); goto cleanup; } } while (0)

int main(void) {
    const size_t size = 16384;
    const hv_ipa_t base = 0x100000;
    int vm = 0, mapped = 0, created = 0, result = 1;
    hv_vcpu_t cpu;
    hv_vcpu_exit_t *state;
    uint64_t word;
    void *ram = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (ram == MAP_FAILED) return 1;
    if (read(0, ram, size) != (ssize_t)size) goto cleanup;
    hv_return_t status = hv_vm_create(NULL);
    if (status == HV_DENIED) {
        result = 77;
        goto cleanup;
    }
    HV(status);
    vm = 1;
    HV(hv_vm_map(ram, base, size, HV_MEMORY_READ | HV_MEMORY_EXEC));
    mapped = 1;
    HV(hv_vcpu_create(&cpu, &state, NULL));
    created = 1;
    HV(hv_vcpu_set_reg(cpu, HV_REG_PC, base));
    HV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3c5));
    HV(hv_vcpu_run(cpu));
    if (state->reason != HV_EXIT_REASON_EXCEPTION) goto cleanup;
    HV(hv_vcpu_get_reg(cpu, HV_REG_X0, &word));
    result = printf("%" PRIu64 " %016" PRIx64 "\n",
                    (uint64_t)(state->exception.syndrome >> 26), word) < 0;
cleanup:
    if (created && hv_vcpu_destroy(cpu) != HV_SUCCESS) result = 1;
    if (mapped && hv_vm_unmap(base, size) != HV_SUCCESS) result = 1;
    if (vm && hv_vm_destroy() != HV_SUCCESS) result = 1;
    if (munmap(ram, size)) result = 1;
    return fflush(stdout) ? 1 : result;
}
