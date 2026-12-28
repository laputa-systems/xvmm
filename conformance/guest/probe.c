/* A guest that runs a list of machine-level operations and reports each result
   on the first serial port. The evaluator writes the list into the script
   section of the image, so one image serves every case and a run can carry
   values the monitor has never seen. The image holds no expected result. */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long u64;

#define COM1 0x3f8
#define LAPIC 0xfee00000UL
#define IOAPIC 0xfec00000UL
#define OPERATIONS 2048
#define BLOB 131072

struct operation { u16 code; u16 width; u32 tag; u64 a, b, c; };
struct script {
    char magic[16];
    u64 count;
    u64 reserved;
    struct operation operations[OPERATIONS];
    u8 blob[BLOB];
};
__attribute__((section(".script"), aligned(4096)))
volatile struct script script = { .magic = "XVMM-PROBE-0001" };

enum {
    PRINT = 1, READ, WRITE, IN, OUT, DUMP, COPY, FILL, WAIT_MEMORY, ROUTE, IRQ_COUNT, IRQ_WAIT, CPUID, RDMSR, WRMSR,
    SLEEP, RESET, TRIPLE, HALT, SERIAL_READ, SUM, CHECK_ZERO, TIMER, START_CPU, RUN_CPU, INFO, REPEAT, TSC, ORDER,
    MATCH, ADD, IDENTITY, PATTERN, CHECK_PATTERN, IRQ_CLEAR, WAIT_CHANGE, BASE, WAIT_SAME, CPUID_BITS, MOVE, WAIT_REACH,
};

extern u8 stubs[], trampoline[], trampoline_end[];
extern volatile u32 processor_id;
int mark(u64 *context) __attribute__((returns_twice));
void resume(u64 *context) __attribute__((noreturn));

struct gate { u16 low, selector; u8 ist, type; u16 middle; u32 high, zero; } __attribute__((packed));
static struct gate idt[256] __attribute__((aligned(16)));
static volatile u64 counts[256];
static u64 context[8];
static volatile int guarded;
static volatile u64 fault_vector, fault_error, fault_address;
static u64 ticks_per_ms = 3000000;

struct work { volatile u32 ready, go, done; volatile u64 address, count; };
static struct work work[8];

static inline void out(u16 port, u32 value, int width) {
    if (width == 1) __asm__ volatile("outb %b0, %w1" :: "a"(value), "Nd"(port));
    else if (width == 2) __asm__ volatile("outw %w0, %w1" :: "a"(value), "Nd"(port));
    else __asm__ volatile("outl %0, %w1" :: "a"(value), "Nd"(port));
}
static inline u32 in(u16 port, int width) {
    u32 value = 0;
    if (width == 1) { u8 v; __asm__ volatile("inb %w1, %b0" : "=a"(v) : "Nd"(port)); value = v; }
    else if (width == 2) { u16 v; __asm__ volatile("inw %w1, %w0" : "=a"(v) : "Nd"(port)); value = v; }
    else __asm__ volatile("inl %w1, %0" : "=a"(value) : "Nd"(port));
    return value;
}
static inline u64 tsc(void) { u32 l, h; __asm__ volatile("lfence; rdtsc" : "=a"(l), "=d"(h)); return ((u64)h << 32) | l; }
static inline u64 rdmsr(u32 n) { u32 l, h; __asm__ volatile("rdmsr" : "=a"(l), "=d"(h) : "c"(n)); return ((u64)h << 32) | l; }
static inline void wrmsr(u32 n, u64 v) { __asm__ volatile("wrmsr" :: "c"(n), "a"((u32)v), "d"((u32)(v >> 32))); }
static inline u64 load(u64 address, int width) {
    if (width == 1) return *(volatile u8 *)address;
    if (width == 2) return *(volatile u16 *)address;
    if (width == 4) return *(volatile u32 *)address;
    return *(volatile u64 *)address;
}
static inline void store(u64 address, u64 value, int width) {
    if (width == 1) *(volatile u8 *)address = value;
    else if (width == 2) *(volatile u16 *)address = value;
    else if (width == 4) *(volatile u32 *)address = value;
    else *(volatile u64 *)address = value;
}

/* A missing serial port reads as ones, so waiting for it is bounded. */
static void put(char c) {
    for (int i = 0; i < 100000 && !(in(COM1 + 5, 1) & 0x20); i++) __asm__ volatile("pause");
    out(COM1, (u8)c, 1);
}
static void text(const char *s) { while (*s) put(*s++); }
static void hex(u64 value, int digits) { while (digits--) put("0123456789abcdef"[(value >> (4 * digits)) & 15]); }
static void number(u64 value) {
    int digits = 1;
    while (digits < 16 && value >> (4 * digits)) digits++;
    hex(value, digits);
}
static void label(u32 tag) { number(tag); put('='); }
static void report(u32 tag, const char *s) { label(tag); text(s); put('\n'); }
static void value(u32 tag, u64 v) { label(tag); number(v); put('\n'); }

/* The kernel's clock page gives the TSC rate without any emulated timer. */
static struct { u32 version, pad; u64 stamp, time; u32 multiplier; signed char shift; u8 flags, rest[2]; }
    volatile clock __attribute__((aligned(64)));
static void calibrate(void) {
    guarded = 1;
    if (!mark(context)) {
        wrmsr(0x4b564d01, (u64)&clock | 1);
        for (int i = 0; i < 1000000 && !clock.multiplier; i++) __asm__ volatile("pause");
        if (clock.multiplier) {
            u64 scaled = (1000000UL << 32) / clock.multiplier;
            ticks_per_ms = clock.shift < 0 ? scaled << -clock.shift : scaled >> clock.shift;
        }
        wrmsr(0x4b564d01, 0);
    }
    guarded = 0;
}
static u64 deadline(u64 ms) { return tsc() + ms * ticks_per_ms; }

void interrupt_main(u64 vector, u64 error, u64 *frame) {
    if (vector < 32) {
        u64 address;
        __asm__ volatile("mov %%cr2, %0" : "=r"(address));
        if (guarded) {
            fault_vector = vector; fault_error = error; fault_address = address;
            __asm__ volatile("sti");
            resume(context);
        }
        text("fatal "); number(vector); put(' '); number(error); put(' '); number(frame[0]); put('\n');
        for (;;) __asm__ volatile("cli; hlt");
    }
    __atomic_fetch_add(&counts[vector], 1, __ATOMIC_SEQ_CST);
    if (vector != 255) *(volatile u32 *)(LAPIC + 0xb0) = 0;
}

static void enable_apic(void) {
    *(volatile u32 *)(LAPIC + 0xf0) = 0x1ff;
    *(volatile u32 *)(LAPIC + 0x80) = 0;
}
static void load_idt(void) {
    struct { u16 limit; u64 base; } __attribute__((packed)) pointer = { sizeof idt - 1, (u64)idt };
    __asm__ volatile("lidt %0" :: "m"(pointer));
}

void processor_main(u32 id) {
    load_idt();
    struct work *w = &work[id];
    w->ready = 1;
    for (u32 seen = 0;;) {
        while (w->go == seen) __asm__ volatile("pause");
        seen = w->go;
        for (u64 i = 0; i < w->count; i++) __atomic_fetch_add((u64 *)w->address, 1, __ATOMIC_SEQ_CST);
        w->done = seen;
    }
}

static int start_cpu(u32 id) {
    if (!id || id >= 8) return 0;
    for (u8 *from = trampoline, *to = (u8 *)0x8000; from < trampoline_end;) *to++ = *from++;
    processor_id = id;
    *(volatile u32 *)(LAPIC + 0x310) = id << 24;
    *(volatile u32 *)(LAPIC + 0x300) = 0x4500;
    for (u64 end = deadline(2); tsc() < end;) __asm__ volatile("pause");
    *(volatile u32 *)(LAPIC + 0x310) = id << 24;
    *(volatile u32 *)(LAPIC + 0x300) = 0x4608;
    for (u64 end = deadline(1000); tsc() < end && !work[id].ready;) __asm__ volatile("pause");
    return work[id].ready;
}

static u64 sum(u64 address, u64 length) {
    u64 hash = 0xcbf29ce484222325;
    for (u64 i = 0; i < length; i++) hash = (hash ^ *(volatile u8 *)(address + i)) * 0x100000001b3;
    return hash;
}
static u64 pattern(u64 seed, u64 address) {
    u64 v = (address ^ seed) * 0x9e3779b97f4a7c15;
    return v ^ (v >> 29);
}
static void quote(u64 address, u64 limit) {
    for (u64 i = 0; i < limit; i++) {
        u8 c = *(volatile u8 *)(address + i);
        if (!c) break;
        put(c >= ' ' && c < 127 ? c : '.');
    }
}

static u32 boot_kind;
static u64 boot_info;
static void information(u32 tag) {
    u64 command = 0, disk = 0, disk_length = 0, map = 0, entries = 0, stride = 0;
    if (boot_kind == 1) {
        volatile u32 *start = (u32 *)boot_info;
        volatile u64 *wide = (u64 *)boot_info;
        label(tag); text("protocol pvh "); number(start[0]); put('\n');
        command = wide[3];
        if (start[3]) { volatile u64 *module = (u64 *)wide[2]; disk = module[0]; disk_length = module[1]; }
        map = wide[5]; entries = start[12]; stride = 24;
    } else {
        volatile u8 *zero = (u8 *)boot_info;
        label(tag); text("protocol linux "); number(load(boot_info + 0x1fe, 2)); put(' '); number(load(boot_info + 0x202, 4)); put('\n');
        command = load(boot_info + 0x228, 4); disk = load(boot_info + 0x218, 4); disk_length = load(boot_info + 0x21c, 4);
        map = boot_info + 0x2d0; entries = zero[0x1e8]; stride = 20;
    }
    label(tag); text("command "); if (command) quote(command, 4096); put('\n');
    label(tag); text("initrd "); number(disk_length); put(' '); number(disk_length ? sum(disk, disk_length) : 0); put('\n');
    for (u64 i = 0; i < entries && i < 64; i++) {
        u64 e = map + i * stride;
        label(tag); text("memory "); number(load(e, 8)); put(' '); number(load(e + 8, 8)); put(' '); number(load(e + 16, 4)); put('\n');
    }
}

/* An address with the top nibble 4 is an offset from a base the guest read
   from a device: bits 56 to 59 name the base. */
static u64 bases[16];
static u64 place(u64 a) { return a >> 60 == 4 ? bases[(a >> 56) & 15] + (a & 0xffffffffffffUL) : a; }

static void halt_until(u64 end) {
    if (tsc() >= end) return;
    /* A timer interrupt bounds the wait. Without one the loop still ends. */
    __asm__ volatile("pause");
}

static int run(volatile struct operation *o, u64 *next) {
    u64 a = place(o->a), b = o->b, c = o->c;
    int width = o->width;
    u32 tag = o->tag;
    switch (o->code) {
    case PRINT: for (u64 i = 0; i < b; i++) put(script.blob[a + i]); put('\n'); break;
    case READ: label(tag); hex(load(a, width), 2 * width); put('\n'); break;
    case WRITE: store(a, b, width); break;
    case IN: {
        u32 v[4];
        int times = b ? b & 3 : 1;
        for (int i = 0; i < times; i++) v[i] = in(a, width);
        label(tag);
        for (int i = 0; i < times; i++) { if (i) put(' '); hex(v[i], 2 * width); }
        put('\n');
        break;
    }
    case OUT: out(a, b, width); break;
    case DUMP: label(tag); for (u64 i = 0; i < b; i++) hex(*(volatile u8 *)(a + i), 2); put('\n'); break;
    case COPY: for (u64 i = 0; i < c; i++) *(volatile u8 *)(a + i) = script.blob[b + i]; break;
    case FILL: for (u64 i = 0; i < b; i++) *(volatile u8 *)(a + i) = c; break;
    case WAIT_MEMORY: {
        u64 end = deadline(c);
        while (load(a, width) != b && tsc() < end) halt_until(end);
        report(tag, load(a, width) == b ? "ok" : "timeout");
        break;
    }
    case WAIT_CHANGE: {
        u64 end = deadline(c);
        while (load(a, width) == b && tsc() < end) halt_until(end);
        report(tag, load(a, width) != b ? "ok" : "timeout");
        break;
    }
    case WAIT_SAME: {
        u64 end = deadline(c);
        while (load(a, width) != load(b, width) && tsc() < end) halt_until(end);
        if (load(a, width) != load(b, width)) report(tag, "timeout");
        break;
    }
    case WAIT_REACH: {
        u64 end = deadline(c);
        while ((short)(load(a, 2) - b) < 0 && tsc() < end) halt_until(end);
        report(tag, (short)(load(a, 2) - b) >= 0 ? "ok" : "timeout");
        break;
    }
    case MOVE: for (u64 i = 0; i < c; i++) *(volatile u8 *)(a + i) = *(volatile u8 *)(b + i); break;
    case ROUTE:
        *(volatile u32 *)IOAPIC = 0x11 + 2 * a; *(volatile u32 *)(IOAPIC + 16) = 0;
        *(volatile u32 *)IOAPIC = 0x10 + 2 * a; *(volatile u32 *)(IOAPIC + 16) = (u32)(b | c);
        break;
    case IRQ_COUNT: value(tag, counts[a & 255]); break;
    case IRQ_CLEAR: counts[a & 255] = 0; break;
    case IRQ_WAIT: {
        u64 end = deadline(c);
        while (counts[a & 255] < b && tsc() < end) halt_until(end);
        report(tag, counts[a & 255] >= b ? "ok" : "timeout");
        break;
    }
    case CPUID: {
        u32 eax = a, ebx, ecx = b, edx;
        __asm__ volatile("cpuid" : "+a"(eax), "=b"(ebx), "+c"(ecx), "=d"(edx));
        label(tag); hex(eax, 8); put(' '); hex(ebx, 8); put(' '); hex(ecx, 8); put(' '); hex(edx, 8); put('\n');
        break;
    }
    case CPUID_BITS: {
        u32 r[4] = { a, 0, 0, 0 };
        __asm__ volatile("cpuid" : "+a"(r[0]), "=b"(r[1]), "+c"(r[2]), "=d"(r[3]));
        value(tag, r[width & 3] & c);
        break;
    }
    case RDMSR: value(tag, rdmsr(a)); break;
    case WRMSR: wrmsr(a, b); break;
    case SLEEP: for (u64 end = deadline(a); tsc() < end;) halt_until(end); break;
    case RESET: out(0x64, 0xfe, 1); for (;;) __asm__ volatile("cli; hlt");
    case TRIPLE: {
        struct { u16 limit; u64 base; } __attribute__((packed)) none = { 0, 0 };
        __asm__ volatile("lidt %0; ud2" :: "m"(none));
        break;
    }
    case HALT: __asm__ volatile("cli; hlt"); break;
    case SERIAL_READ: {
        u64 end = deadline(a);
        while (!(in(COM1 + 5, 1) & 1) && tsc() < end) halt_until(end);
        label(tag); if (in(COM1 + 5, 1) & 1) hex(in(COM1, 1), 2); else text("timeout"); put('\n');
        break;
    }
    case SUM: value(tag, sum(a, b)); break;
    case CHECK_ZERO: {
        u64 i = 0;
        while (i < b && !*(volatile u64 *)(a + i)) i += 8;
        label(tag); if (i >= b) text("ok"); else { text("nonzero "); number(a + i); } put('\n');
        break;
    }
    case PATTERN: for (u64 i = 0; i < b; i += 8) *(volatile u64 *)(a + i) = pattern(c, a + i); break;
    case CHECK_PATTERN: {
        u64 i = 0;
        while (i < b && *(volatile u64 *)(a + i) == pattern(c, a + i)) i += 8;
        label(tag); if (i >= b) text("ok"); else { text("wrong "); number(a + i); } put('\n');
        break;
    }
    case TIMER:
        *(volatile u32 *)(LAPIC + 0x3e0) = 0xb;
        *(volatile u32 *)(LAPIC + 0x320) = (b & 255) | (c ? 0x20000 : 0);
        *(volatile u32 *)(LAPIC + 0x380) = a;
        break;
    case START_CPU: report(tag, start_cpu(a) ? "ok" : "timeout"); break;
    case RUN_CPU:
        if (a >= 8 || !work[a].ready) { report(tag, "absent"); break; }
        work[a].address = b; work[a].count = c; __atomic_thread_fence(__ATOMIC_SEQ_CST); work[a].go++;
        break;
    case INFO: information(tag); break;
    case REPEAT: if (script.blob[c] < b) { script.blob[c]++; *next = a; } else script.blob[c] = 0; break;
    case TSC: store(a, tsc(), 8); break;
    case ORDER: report(tag, load(a, 8) <= load(b, 8) ? "ok" : "bad"); break;
    case MATCH: {
        u64 i = 0;
        while (i < c && *(volatile u8 *)(a + i) == script.blob[b + i]) i++;
        label(tag); if (i == c) text("ok"); else { text("differs "); number(i); } put('\n');
        break;
    }
    case BASE: bases[a & 15] = (load(b, 4) | load(b + 4, 4) << 32) & c; break;
    case ADD: __atomic_fetch_add((u64 *)a, b, __ATOMIC_SEQ_CST); break;
    case IDENTITY: value(tag, *(volatile u32 *)(LAPIC + 0x20) >> 24); break;
    default: report(tag, "unknown"); return 0;
    }
    return 1;
}

void probe_main(u32 kind, u64 info) {
    boot_kind = kind;
    boot_info = info;
    for (int i = 0; i < 256; i++) {
        u64 stub = (u64)stubs + 16 * i;
        idt[i] = (struct gate){ stub, 8, 0, 0x8e, stub >> 16, stub >> 32, 0 };
    }
    load_idt();
    calibrate();
    enable_apic();
    out(0x21, 0xff, 1); out(0xa1, 0xff, 1);
    __asm__ volatile("sti");
    text("probe\n");
    volatile u64 at = 0;
    while (at < script.count) {
        u64 next = at + 1;
        volatile struct operation *o = &script.operations[at];
        if (!mark(context)) {
            guarded = 1;
            run(o, &next);
        } else {
            label(o->tag); text("fault "); number(fault_vector); put(' '); number(fault_error); put(' '); number(fault_address); put('\n');
        }
        guarded = 0;
        at = next;
    }
    text("end\n");
    out(0x64, 0xfe, 1);
}
