// Throwaway spike (issue #6). A tiny C shim over getattrlistbulk(2) and setiopolicy_np(3) so the Swift
// side never has to walk a packed attribute buffer by hand.
#ifndef SCANSHIM_H
#define SCANSHIM_H

#include <stdint.h>
#include <sys/types.h>

/// One directory entry decoded from a getattrlistbulk buffer. `name` points into the caller's buffer and
/// is valid until the next scan_bulk_read call on that buffer.
typedef struct {
    const char *name;
    uint32_t objtype;        // VREG, VDIR, VLNK, ... (sys/vnode.h)
    uint32_t flags;          // st_flags (SF_DATALESS, UF_COMPRESSED, ...)
    uint64_t fileid;         // ATTR_CMN_FILEID (inode number)
    int32_t devid;           // ATTR_CMN_DEVID
    uint32_t linkcount;      // ATTR_FILE_LINKCOUNT (files only)
    uint32_t mountstatus;    // ATTR_DIR_MOUNTSTATUS (dirs only)
    uint64_t allocsize;      // ATTR_FILE_ALLOCSIZE or ATTR_DIR_ALLOCSIZE
    uint64_t privatesize;    // ATTR_CMNEXT_PRIVATESIZE, bytes not shared with a clone
    uint64_t extflags;       // ATTR_CMNEXT_EXT_FLAGS (EF_MAY_SHARE_BLOCKS, EF_IS_PURGEABLE, ...)
    uint32_t error;          // ATTR_CMN_ERROR, 0 if the entry's attributes are valid
    uint8_t has_allocsize;
    uint8_t has_privatesize;
    uint8_t has_extflags;
    uint8_t has_linkcount;
} scan_entry;

/// Calls getattrlistbulk once on `dirfd` and decodes up to `max` entries into `out`. `extended` is a mask of
/// SCAN_EXT_PRIVATESIZE / SCAN_EXT_FLAGS, requested through FSOPT_ATTR_CMN_EXTENDED (0 = none).
/// Returns the number of entries (0 at the end of the directory) or -1 with errno set.
int scan_bulk_read(int dirfd, void *buf, size_t bufsize, scan_entry *out, int max, int extended);

#define SCAN_EXT_PRIVATESIZE 1
#define SCAN_EXT_FLAGS 2

/// setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF).
/// scope: 0 = process, 1 = thread. Returns 0 or -1 with errno set.
int scan_disable_materialization(int scope);

/// getiopolicy_np for the dataless materialization policy. Returns the policy value or -1.
int scan_materialization_policy(int scope);

#endif
