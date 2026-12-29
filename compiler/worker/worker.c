// Ternlo's one-shot integer worker. No dynamic loader, plugins or host paths.
// Input is accepted only after installing and testing the syscall allowlist.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdint.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#if defined(__aarch64__)
#define ARCH AUDIT_ARCH_AARCH64
#elif defined(__x86_64__)
#define ARCH AUDIT_ARCH_X86_64
#else
#error Unsupported Linux architecture
#endif
#define ALLOW(n) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_##n, 0, 1), \
                 BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)

static void require(int ok) { if (!ok) _exit(72); }

static void limit(int resource, rlim_t value) {
    struct rlimit r = {value, value};
    require(setrlimit(resource, &r) == 0);
    require(getrlimit(resource, &r) == 0 && r.rlim_max == value);
}

static void expire(int sig) { _exit(128 + sig); }

static void isolate(void) {
    require(getuid() == 65534 && getgid() == 65534);
    require(prctl(PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) == 1);
    require(prctl(PR_GET_SECCOMP, 0, 0, 0, 0) == 2);
    require(clearenv() == 0);
    require(syscall(SYS_close_range, 3u, ~0u, 0u) == 0);
    require(fcntl(3, F_GETFD) == -1 && errno == EBADF);
    limit(RLIMIT_CPU, 2);
    limit(RLIMIT_AS, 16 * 1024 * 1024);
    limit(RLIMIT_NOFILE, 3);
    limit(RLIMIT_NPROC, 1);
    limit(RLIMIT_CORE, 0);
    limit(RLIMIT_FSIZE, 0);
    require(signal(SIGALRM, expire) != SIG_ERR);
    alarm(5);
    struct sock_filter rules[] = {
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, ARCH, 1, 0),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_KILL_PROCESS),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, offsetof(struct seccomp_data, nr)),
        ALLOW(read), ALLOW(write), ALLOW(exit), ALLOW(exit_group),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_ERRNO | EPERM)
    };
    struct sock_fprog filter = {sizeof rules/sizeof *rules, rules};
    require(prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &filter) == 0);
    require(syscall(SYS_openat, AT_FDCWD, "/proc/self/environ", O_RDONLY, 0) == -1 && errno == EPERM);
    require(socket(AF_INET, SOCK_STREAM, 0) == -1 && errno == EPERM);
    require(syscall(SYS_clone, ~0UL, 0, 0, 0, 0) == -1 && errno == EPERM);
    require(syscall(SYS_execve, "", NULL, NULL) == -1 && errno == EPERM);
    require(syscall(SYS_getpid) == -1 && errno == EPERM);
}

static void input(uint8_t *p, size_t n) {
    while (n) {
        ssize_t got = read(0, p, n);
        require(got > 0);
        p += got;
        n -= (size_t)got;
    }
}

static int64_t number(const uint8_t *p) {
    uint64_t x = 0;
    for (int i=0; i<8; ++i) x = (x << 8) | p[i];
    return (int64_t)x;
}

// Bounded straight-line stack instructions. Overflow is a rejected result.
static int64_t run(const uint8_t *code, int n, int64_t x) {
    int64_t stack[128];
    int sp=0;
    for (int pc=0; pc<n;) {
        int op = code[pc++];
        if (op == 1 || op == 2) {
            require(sp < 128);
            if (op == 1) stack[sp++] = x;
            else {
                require(pc+8 <= n);
                stack[sp++] = number(code+pc);
                pc += 8;
            }
        } else {
            require(sp >= 2);
            int64_t b=stack[--sp], a=stack[sp-1], r;
            switch (op) {
                case 3: require(!__builtin_add_overflow(a,b,&r)); break;
                case 4: require(!__builtin_sub_overflow(a,b,&r)); break;
                case 5: require(!__builtin_mul_overflow(a,b,&r)); break;
                default: _exit(73);
            }
            stack[sp-1]=r;
        }
    }
    require(sp == 1);
    return stack[0];
}

int main(void) {
    isolate();
    require(write(1,"TLW1",4)==4);
    uint8_t header[22],code[4096];
    input(header,sizeof header);
    require(!memcmp(header,"RUN1",4));
    int len=header[20]*256+header[21];
    require(len>0 && len<=4096);
    input(code,len);
    uint64_t v=(uint64_t)run(code,len,number(header+12));
    memcpy(header,"OUT1",4);
    for (int i=19; i>=12; --i) { header[i]=v; v>>=8; }
    require(write(1,header,20)==20);
    return 0;
}
