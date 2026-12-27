/* The only program of the Linux guests. It performs the actions named by the
   kernel argument xv= and prints each result on the console. */

typedef unsigned long u64;
typedef long s64;

static inline s64 call(s64 n, s64 a, s64 b, s64 c, s64 d, s64 e) {
    s64 result;
    register s64 r10 __asm__("r10") = d;
    register s64 r8 __asm__("r8") = e;
    __asm__ volatile("syscall" : "=a"(result) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8) : "rcx", "r11", "memory");
    return result;
}
enum { READ = 0, WRITE = 1, OPEN = 2, CLOSE = 3, LSEEK = 8, NANOSLEEP = 35, FSYNC = 74, MOUNT = 165, REBOOT = 169, AFFINITY = 204, CLOCK = 228 };

static char line[4096], arguments[4096];
static unsigned char block[65536] __attribute__((aligned(4096)));
static int used;

static void add(const char *s) { while (*s && used < 4000) line[used++] = *s++; }
static void number(u64 value) {
    char digits[24];
    int n = 0;
    do digits[n++] = '0' + value % 10; while (value /= 10);
    while (n) line[used++] = digits[--n];
}
static void hex(u64 value) { for (int i = 60; i >= 0; i -= 4) line[used++] = "0123456789abcdef"[(value >> i) & 15]; }
static void begin(const char *s) { used = 0; add("guest: "); add(s); }
static void end(void) { line[used++] = '\n'; call(WRITE, 1, (s64)line, used, 0, 0); }
static void result(s64 value) { if (value < 0) { add("error "); number(-value); } else add("ok"); end(); }
static int is(const char *a, const char *b) { while (*a && *a == *b) a++, b++; return !*b && (!*a || *a == ',' || *a == ' ' || *a == '\n' || *a == ':'); }
static u64 now(void) { u64 t[2]; call(CLOCK, 1, (s64)t, 0, 0, 0); return t[0] * 1000000000 + t[1]; }
static u64 mixed(u64 hash, u64 n) { for (u64 i = 0; i < n; i++) hash = (hash ^ block[i]) * 1099511628211; return hash; }

static void show_file(const char *name, const char *path) {
    begin(name);
    s64 file = call(OPEN, (s64)path, 0, 0, 0, 0);
    if (file < 0) { result(file); return; }
    s64 n = call(READ, file, (s64)(line + used), 3000, 0, 0);
    if (n > 0) used += line[used + n - 1] == '\n' ? n - 1 : n;
    call(CLOSE, file, 0, 0, 0, 0);
    end();
}
static void processors(void) {
    unsigned char mask[128] = {0};
    s64 n = call(AFFINITY, 0, sizeof mask, (s64)mask, 0, 0);
    int count = 0;
    for (s64 i = 0; i < n * 8; i++) count += mask[i / 8] >> (i % 8) & 1;
    begin("processors "); number(count); end();
}
static void timer(void) {
    u64 wait[2] = { 0, 50000000 }, start = now();
    for (int i = 0; i < 4; i++) call(NANOSLEEP, (s64)wait, 0, 0, 0, 0);
    u64 passed = now() - start;
    begin("timer "); add(passed >= 200000000 && passed < 5000000000 ? "ok" : "wrong"); end();
}
static s64 open_disk(int flags) {
    for (int i = 0; i < 100; i++) {
        s64 file = call(OPEN, (s64)"/dev/vda", flags, 0, 0, 0);
        if (file != -2 && file != -6) return file;
        u64 wait[2] = { 0, 20000000 };
        call(NANOSLEEP, (s64)wait, 0, 0, 0, 0);
    }
    return -2;
}
static void read_disk(void) {
    begin("disk ");
    s64 file = open_disk(0), n;
    if (file < 0) { result(file); return; }
    u64 hash = 14695981039346656037ull, total = 0;
    while ((n = call(READ, file, (s64)block, sizeof block, 0, 0)) > 0) { hash = mixed(hash, n); total += n; }
    call(CLOSE, file, 0, 0, 0, 0);
    if (n < 0) { result(n); return; }
    number(total); add(" "); hex(hash); end();
}
static void write_disk(void) {
    begin("write ");
    s64 file = open_disk(2);
    if (file < 0) { result(file); return; }
    for (u64 i = 0; i < sizeof block; i++) block[i] = i * 7 + (i >> 8);
    s64 n = call(LSEEK, file, 65536, 0, 0, 0);
    if (n >= 0) n = call(WRITE, file, (s64)block, sizeof block, 0, 0);
    if (n >= 0) n = call(FSYNC, file, 0, 0, 0, 0);
    call(CLOSE, file, 0, 0, 0, 0);
    result(n);
}

void start(void) {
    call(MOUNT, (s64)"dev", (s64)"/dev", (s64)"devtmpfs", 0, 0);
    call(MOUNT, (s64)"proc", (s64)"/proc", (s64)"proc", 0, 0);
    s64 console = call(OPEN, (s64)"/dev/console", 2, 0, 0, 0);
    if (console == 0) { call(32, 0, 0, 0, 0, 0); call(32, 0, 0, 0, 0, 0); }
    s64 file = call(OPEN, (s64)"/proc/cmdline", 0, 0, 0, 0);
    call(READ, file, (s64)arguments, sizeof arguments - 1, 0, 0);
    call(CLOSE, file, 0, 0, 0, 0);
    const char *at = arguments;
    while (*at && !(at[0] == 'x' && at[1] == 'v' && at[2] == '=')) at++;
    if (*at) at += 3;
    begin("started"); end();
    while (*at && *at != ' ' && *at != '\n') {
        if (is(at, "processors")) processors();
        else if (is(at, "arguments")) show_file("arguments ", "/proc/cmdline");
        else if (is(at, "token")) show_file("token ", "/token");
        else if (is(at, "timer")) timer();
        else if (is(at, "read")) read_disk();
        else if (is(at, "write")) write_disk();
        else { begin("unknown"); end(); }
        while (*at && *at != ',' && *at != ' ' && *at != '\n') at++;
        if (*at == ',') at++;
    }
    begin("finished"); end();
    call(REBOOT, 4276215469, 672274793, 19088743, 0, 0);
    for (;;) call(NANOSLEEP, (s64)(u64[2]){ 1, 0 }, 0, 0, 0, 0);
}
__asm__(".globl _start\n_start: xor %ebp, %ebp\n and $-16, %rsp\n call start\n");
