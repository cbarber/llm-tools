// Overlay mounts in the VM open shared files with O_NOATIME, which Linux allows
// only to a file's owner. Root owns the Nix store, so msb's open would fail.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdarg.h>
#include <sys/syscall.h>
#include <unistd.h>

int openat(int dir, const char *path, int flags, ...) {
  va_list args;
  va_start(args, flags);
  mode_t mode = flags & (O_CREAT | __O_TMPFILE) ? va_arg(args, mode_t) : 0;
  va_end(args);
  return syscall(SYS_openat, dir, path, flags & ~O_NOATIME, mode);
}
