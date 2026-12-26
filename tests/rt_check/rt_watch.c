// The watcher of tools/rt_check.sh, loaded into Godot with LD_PRELOAD.
//
// The extension, built with rt_check=yes, calls synth_rt_enter() and
// synth_rt_leave() around everything its audio thread does. In between, on that
// thread, each call below that may wait is recorded with its stack. It takes the
// place of the C library's functions, so calls that the engine makes for the
// extension count too.
//
// Into the file named by SYNTH_RT_REPORT it appends:
//   V <pid> <number> <kind>        a stack not seen before, followed by
//   F <module> <offset> <symbol>   its frames, the innermost first
//   C <pid> <number> <count>       at exit: how often each happened
//   D <pid> <count>                at exit: calls whose new stack did not fit any more
//   E <pid> <main> <other>         at exit: entries of the mix, on the main thread and others
//
// Nothing here may allocate between the marks: fixed tables, and write().
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define TLS __thread __attribute__((tls_model("initial-exec")))
#define EXPORT __attribute__((visibility("default")))
#define MAX_FRAMES 48
#define MAX_STACKS 4096

extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void *__libc_memalign(size_t, size_t);
extern void __libc_free(void *);

static TLS int depth; // Marks entered
static TLS int busy; // In the recorder

static struct {
	uint64_t hash;
	long count;
} stacks[MAX_STACKS];
static int stack_count;
static volatile char table_lock;
static long dropped; // Calls with a stack that no longer fitted in the table
static long main_entries;
static long other_entries;
static int report = -1;

static void say(const char *p_text, int p_length) {
	if (report >= 0 && p_length > 0) {
		long ignored = syscall(SYS_write, report, p_text, (size_t)p_length);
		(void)ignored;
	}
}

static __attribute__((noinline)) void record(const char *p_kind) {
	if (depth == 0 || busy) {
		return;
	}
	busy = 1;
	const int saved_errno = errno;
	void *frames[MAX_FRAMES];
	const int count = backtrace(frames, MAX_FRAMES);
	uint64_t hash = 1469598103934665603ULL;
	for (const char *c = p_kind; *c; c++) {
		hash = (hash ^ (uint64_t)*c) * 1099511628211ULL;
	}
	for (int i = 0; i < count; i++) {
		hash = (hash ^ (uint64_t)(uintptr_t)frames[i]) * 1099511628211ULL;
	}
	while (__atomic_test_and_set(&table_lock, __ATOMIC_ACQUIRE)) {
	}
	int at = 0;
	while (at < stack_count && stacks[at].hash != hash) {
		at++;
	}
	if (at < MAX_STACKS) {
		if (at == stack_count) {
			stack_count++;
			stacks[at].hash = hash;
			char line[1024];
			int length = snprintf(line, sizeof(line), "V\t%d\t%d\t%s\n", (int)getpid(), at, p_kind);
			say(line, length);
			// Resolved now: the extension is unloaded before the process ends.
			// Frame 0 is this function.
			for (int i = 1; i < count; i++) {
				Dl_info info;
				memset(&info, 0, sizeof(info));
				dladdr(frames[i], &info);
				length = snprintf(line, sizeof(line), "F\t%s\t%#lx\t%.700s\n", info.dli_fname ? info.dli_fname : "?",
						(unsigned long)((char *)frames[i] - (char *)info.dli_fbase), info.dli_sname ? info.dli_sname : "");
				say(line, length < (int)sizeof(line) ? length : (int)sizeof(line) - 1);
			}
		}
		stacks[at].count++;
	} else {
		dropped++;
	}
	__atomic_clear(&table_lock, __ATOMIC_RELEASE);
	errno = saved_errno;
	busy = 0;
}

EXPORT void synth_rt_enter(void) {
	if (depth++ == 0) {
		__atomic_add_fetch(syscall(SYS_gettid) == getpid() ? &main_entries : &other_entries, 1, __ATOMIC_RELAXED);
	}
}

EXPORT void synth_rt_leave(void) {
	depth--;
}

static void finish(void) {
	char line[128];
	for (int i = 0; i < stack_count; i++) {
		say(line, snprintf(line, sizeof(line), "C\t%d\t%d\t%ld\n", (int)getpid(), i, stacks[i].count));
	}
	if (dropped > 0) {
		say(line, snprintf(line, sizeof(line), "D\t%d\t%ld\n", (int)getpid(), dropped));
	}
	if (main_entries + other_entries > 0) {
		say(line, snprintf(line, sizeof(line), "E\t%d\t%ld\t%ld\n", (int)getpid(), main_entries, other_entries));
	}
}

static __attribute__((constructor)) void start(void) {
	const char *path = getenv("SYNTH_RT_REPORT");
	if (path) {
		report = (int)syscall(SYS_openat, AT_FDCWD, path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0644);
	}
	void *frames[2];
	backtrace(frames, 2); // Its first call loads a library, which allocates
	atexit(finish);
}

// Godot loads extensions with RTLD_DEEPBIND, which would give them the C
// library's own functions instead of those below.
EXPORT void *dlopen(const char *p_path, int p_mode) {
	static void *(*next)(const char *, int);
	if (!next) {
		next = (void *(*)(const char *, int))dlsym(RTLD_NEXT, "dlopen");
	}
	return next(p_path, p_mode & ~RTLD_DEEPBIND);
}

// Memory

EXPORT void *malloc(size_t p_size) {
	record("malloc");
	return __libc_malloc(p_size);
}

EXPORT void *calloc(size_t p_count, size_t p_size) {
	record("calloc");
	return __libc_calloc(p_count, p_size);
}

EXPORT void *realloc(void *p_block, size_t p_size) {
	record("realloc");
	return __libc_realloc(p_block, p_size);
}

EXPORT void free(void *p_block) {
	if (p_block) {
		record("free");
	}
	__libc_free(p_block);
}

EXPORT void *memalign(size_t p_alignment, size_t p_size) {
	record("memalign");
	return __libc_memalign(p_alignment, p_size);
}

EXPORT void *aligned_alloc(size_t p_alignment, size_t p_size) {
	record("aligned_alloc");
	return __libc_memalign(p_alignment, p_size);
}

EXPORT int posix_memalign(void **r_block, size_t p_alignment, size_t p_size) {
	record("posix_memalign");
	if (p_alignment % sizeof(void *) != 0 || (p_alignment & (p_alignment - 1)) != 0 || p_alignment == 0) {
		return EINVAL;
	}
	void *block = __libc_memalign(p_alignment, p_size);
	if (!block) {
		return ENOMEM;
	}
	*r_block = block;
	return 0;
}

// Locks, waits, sleeps and files: the next definition of the name.

#define NEXT(m_name)                                               \
	static __typeof__(&m_name) next;                               \
	if (!next) {                                                   \
		next = (__typeof__(&m_name))dlsym(RTLD_NEXT, #m_name);     \
	}
// Those with an old version of the same name, which plain dlsym() may give.
#define NEXT_VERSION(m_name)                                                      \
	static __typeof__(&m_name) next;                                              \
	if (!next) {                                                                  \
		next = (__typeof__(&m_name))dlvsym(RTLD_NEXT, #m_name, "GLIBC_2.3.2");    \
		if (!next) {                                                              \
			next = (__typeof__(&m_name))dlsym(RTLD_NEXT, #m_name);                \
		}                                                                         \
	}

#define WATCH(m_return, m_name, m_parameters, m_arguments) \
	EXPORT m_return m_name m_parameters {                  \
		record(#m_name);                                   \
		NEXT(m_name)                                       \
		return next m_arguments;                           \
	}

WATCH(int, pthread_mutex_lock, (pthread_mutex_t * p_mutex), (p_mutex))
WATCH(int, pthread_rwlock_rdlock, (pthread_rwlock_t * p_lock), (p_lock))
WATCH(int, pthread_rwlock_wrlock, (pthread_rwlock_t * p_lock), (p_lock))
WATCH(int, pthread_join, (pthread_t p_thread, void **r_value), (p_thread, r_value))
WATCH(int, sem_wait, (sem_t * p_semaphore), (p_semaphore))
WATCH(int, sem_timedwait, (sem_t * p_semaphore, const struct timespec *p_until), (p_semaphore, p_until))
WATCH(int, nanosleep, (const struct timespec *p_time, struct timespec *r_left), (p_time, r_left))
WATCH(int, clock_nanosleep, (clockid_t p_clock, int p_flags, const struct timespec *p_time, struct timespec *r_left), (p_clock, p_flags, p_time, r_left))
WATCH(int, usleep, (useconds_t p_time), (p_time))
WATCH(int, sched_yield, (void), ())
WATCH(FILE *, fopen, (const char *p_path, const char *p_mode), (p_path, p_mode))
WATCH(FILE *, fopen64, (const char *p_path, const char *p_mode), (p_path, p_mode))
WATCH(size_t, fread, (void *r_data, size_t p_size, size_t p_count, FILE *p_file), (r_data, p_size, p_count, p_file))
WATCH(size_t, fwrite, (const void *p_data, size_t p_size, size_t p_count, FILE *p_file), (p_data, p_size, p_count, p_file))
WATCH(int, fflush, (FILE * p_file), (p_file))
WATCH(ssize_t, read, (int p_file, void *r_data, size_t p_size), (p_file, r_data, p_size))
WATCH(ssize_t, write, (int p_file, const void *p_data, size_t p_size), (p_file, p_data, p_size))

EXPORT int pthread_cond_wait(pthread_cond_t *p_condition, pthread_mutex_t *p_mutex) {
	record("pthread_cond_wait");
	NEXT_VERSION(pthread_cond_wait)
	return next(p_condition, p_mutex);
}

EXPORT int pthread_cond_timedwait(pthread_cond_t *p_condition, pthread_mutex_t *p_mutex, const struct timespec *p_until) {
	record("pthread_cond_timedwait");
	NEXT_VERSION(pthread_cond_timedwait)
	return next(p_condition, p_mutex, p_until);
}

#define WATCH_OPEN(m_name)                                  \
	EXPORT int m_name(const char *p_path, int p_flags, ...) { \
		mode_t mode = 0;                                    \
		if (p_flags & (O_CREAT | O_TMPFILE)) {              \
			va_list arguments;                              \
			va_start(arguments, p_flags);                   \
			mode = va_arg(arguments, mode_t);               \
			va_end(arguments);                              \
		}                                                   \
		record(#m_name);                                    \
		static int (*next)(const char *, int, ...);         \
		if (!next) {                                        \
			next = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, #m_name); \
		}                                                   \
		return next(p_path, p_flags, mode);                 \
	}

WATCH_OPEN(open)
WATCH_OPEN(open64)
