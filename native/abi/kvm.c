#include <fcntl.h>
#include <linux/kvm.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include "page.h"

_Static_assert(KVM_GET_API_VERSION == 44544 && KVM_API_VERSION == 12, "KVM API");
_Static_assert(KVM_CHECK_EXTENSION == 44547 && KVM_CAP_USER_MEMORY == 3, "KVM capability");
_Static_assert(KVM_GET_VCPU_MMAP_SIZE == 44548, "KVM mapping");

#define CHECK(expr) do { if (!(expr)) { perror(#expr); goto cleanup; } } while (0)

int main(void) {
    int kvm = -1, vm = -1, cpu = -1, size = 0, result = 1;
    void *ram = MAP_FAILED;
    struct kvm_run *state = MAP_FAILED;
    struct kvm_userspace_memory_region region = {
        .guest_phys_addr = 0x100000, .memory_size = 4096
    };
    struct kvm_regs regs = {.rip = region.guest_phys_addr, .rflags = 2};
    struct kvm_sregs sregs;

    CHECK((kvm = open("/dev/kvm", O_RDWR | O_CLOEXEC)) >= 0);
    CHECK(ioctl(kvm, KVM_GET_API_VERSION, 0) == KVM_API_VERSION);
    CHECK(ioctl(kvm, KVM_CHECK_EXTENSION, KVM_CAP_USER_MEMORY) > 0);
    CHECK(ioctl(kvm, KVM_CHECK_EXTENSION, KVM_CAP_IMMEDIATE_EXIT) > 0);
    CHECK((size = ioctl(kvm, KVM_GET_VCPU_MMAP_SIZE, 0)) >= (int)sizeof(*state));
    CHECK((vm = ioctl(kvm, KVM_CREATE_VM, 0)) >= 0);
    ram = mmap(NULL, region.memory_size, PROT_READ | PROT_WRITE,
               MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(ram != MAP_FAILED);
    if (read_page(ram, region.memory_size)) goto cleanup;
    region.userspace_addr = (uintptr_t)ram;
    CHECK(ioctl(vm, KVM_SET_USER_MEMORY_REGION, &region) == 0);
    CHECK((cpu = ioctl(vm, KVM_CREATE_VCPU, 0)) >= 0);
    state = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, cpu, 0);
    CHECK(state != MAP_FAILED);
    CHECK(ioctl(cpu, KVM_GET_SREGS, &sregs) == 0);
    sregs.cr0 |= 1;
    sregs.cs = (struct kvm_segment){.selector = 8, .limit = UINT32_MAX,
        .type = 11, .present = 1, .db = 1, .s = 1, .g = 1};
    sregs.ds = sregs.es = sregs.ss = (struct kvm_segment){.selector = 16,
        .limit = UINT32_MAX, .type = 3, .present = 1, .db = 1, .s = 1, .g = 1};
    CHECK(ioctl(cpu, KVM_SET_SREGS, &sregs) == 0);
    CHECK(ioctl(cpu, KVM_SET_REGS, &regs) == 0);
    state->immediate_exit = 1;
    CHECK(ioctl(cpu, KVM_RUN, 0) == -1 && errno == EINTR);
    state->immediate_exit = 0;
    for (int exits = 0; exits < 64; ++exits) {
        CHECK(ioctl(cpu, KVM_RUN, 0) == 0);
        if (state->exit_reason == KVM_EXIT_HLT) {
            result = 0;
            break;
        }
        CHECK(state->exit_reason == KVM_EXIT_IO);
        CHECK(state->io.direction == KVM_EXIT_IO_OUT && state->io.size == 1);
        CHECK(state->io.count == 1 && state->io.data_offset < (uint64_t)size);
        CHECK(printf("%u %u\n", state->io.port,
                     ((unsigned char *)state)[state->io.data_offset]) > 0);
    }
    if (result) fprintf(stderr, "guest did not halt within 64 exits\n");
cleanup:
    if (state != MAP_FAILED && munmap(state, size)) result = 1;
    if (cpu >= 0 && close(cpu)) result = 1;
    if (vm >= 0 && close(vm)) result = 1;
    if (ram != MAP_FAILED && munmap(ram, region.memory_size)) result = 1;
    if (kvm >= 0 && close(kvm)) result = 1;
    return result || fflush(stdout);
}
