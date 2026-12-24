// C shim for the disk scanner (docs/STACK.md, "Disk scanner"; docs/research/DISK-SCAN.md). getattrlistbulk(2) packs
// a variable set of attributes per entry; this decodes only the attributes the entry's `returned` set says are present,
// so Swift never walks the packed buffer. Everything here is read-only.
//
// The functions are thread-safe: each call works only on the buffers it's given.

#ifndef WHOLESCAN_H
#define WHOLESCAN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

/// Also request `ATTR_CMNEXT_PRIVATESIZE` (bytes not shared with an APFS clone). About 40% slower, so the main pass
/// leaves it out (DISK-SCAN.md).
#define WHOLE_SCAN_PRIVATE_SIZE 1u

/// One entry decoded from an attribute buffer. Fields the file system didn't return are 0.
typedef struct {
    /// The entry's name, NUL-terminated, pointing into the caller's buffer: valid until the buffer is reused.
    const char *_Nullable name;
    /// `enum vtype` (sys/vnode.h): VREG 1, VDIR 2, VLNK 5, ...
    uint32_t objtype;
    /// `st_flags` (`SF_DATALESS`, ...).
    uint32_t flags;
    /// `ATTR_CMN_FILEID`, the inode number.
    uint64_t fileid;
    /// `ATTR_CMN_DEVID`, the volume.
    int32_t devid;
    /// `ATTR_FILE_LINKCOUNT`. Files only.
    uint32_t linkcount;
    /// `ATTR_DIR_MOUNTSTATUS` (`DIR_MNTSTATUS_MNTPOINT`). Directories only.
    uint32_t mountstatus;
    /// `ATTR_FILE_ALLOCSIZE` or `ATTR_DIR_ALLOCSIZE`: bytes allocated on disk.
    uint64_t allocsize;
    /// `ATTR_FILE_DATALENGTH`: the logical size, also known for an iCloud-only (dataless) file. Files only.
    uint64_t datalength;
    /// `ATTR_CMNEXT_PRIVATESIZE`, when requested with `WHOLE_SCAN_PRIVATE_SIZE` and returned (`has_privatesize`).
    uint64_t privatesize;
    /// `ATTR_CMNEXT_EXT_FLAGS` (`EF_MAY_SHARE_BLOCKS`, ...).
    uint64_t extflags;
    /// `ATTR_CMN_ERROR`: an errno when the entry's attributes couldn't be read, else 0. Bulk reads only.
    uint32_t error;
    bool has_privatesize;
    /// The file system returned every attribute the scanner needs for this kind of entry: volume, type, flags and file
    /// id for all; mount status for a folder; link count, allocated and logical size for a regular file. (A folder's
    /// own size is 0 on APFS, and symlinks and special files count 0 when their size is missing.)
    bool complete;
} WholeScanEntry;

/// The most entries one `whole_scan_read` can return for a buffer of `bufsize` bytes.
size_t whole_scan_max_entries(size_t bufsize);

/// One `getattrlistbulk` call on the directory `dirfd` (`FSOPT_NOFOLLOW`), decoded into `out`, which must hold
/// `whole_scan_max_entries(bufsize)` entries. `options` is 0 or `WHOLE_SCAN_PRIVATE_SIZE`. Returns the number of
/// entries, 0 at the end of the directory, or -1 with errno set.
int whole_scan_read(int dirfd, void *buf, size_t bufsize, WholeScanEntry *out, uint32_t options);

/// The same attributes for one path with `getattrlist` (`FSOPT_NOFOLLOW | FSOPT_NOFOLLOW_ANY`: a symlink is described,
/// never followed, and a symlink in an earlier component fails the call with ELOOP).
/// `name` is left NULL and `error` 0. Returns 0, or -1 with errno set.
int whole_scan_stat(const char *path, void *buf, size_t bufsize, WholeScanEntry *out, uint32_t options);

/// Decodes the one packed entry at `entry` (`size` bytes available), as `whole_scan_read` does for each. False when it's
/// malformed. For tests.
bool whole_scan_decode(const void *entry, size_t size, WholeScanEntry *out);

/// Turns iCloud dataless materialization off for the calling thread and reads it back with `getiopolicy_np`. True only
/// when the thread's policy is then `IOPOL_MATERIALIZE_DATALESS_FILES_OFF`.
bool whole_scan_disable_materialization(void);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif  // WHOLESCAN_H
