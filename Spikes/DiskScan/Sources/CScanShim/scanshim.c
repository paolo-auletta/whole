#include "scanshim.h"

#include <string.h>
#include <sys/attr.h>
#include <sys/errno.h>
#include <sys/resource.h>
#include <unistd.h>

#define CMN_ATTRS                                                                                       \
    (ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS |  \
     ATTR_CMN_FILEID | ATTR_CMN_ERROR)
#define DIR_ATTRS (ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
#define FILE_ATTRS (ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)

// Unaligned reads: attributes are only 4-byte aligned, so 64-bit values go through memcpy.
#define TAKE(dst, cursor)                                                                               \
    do {                                                                                                \
        memcpy(&(dst), (cursor), sizeof(dst));                                                          \
        (cursor) += sizeof(dst);                                                                        \
    } while (0)

int scan_bulk_read(int dirfd, void *buf, size_t bufsize, scan_entry *out, int max, int extended) {
    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = CMN_ATTRS;
    al.dirattr = DIR_ATTRS;
    al.fileattr = FILE_ATTRS;
    uint64_t options = FSOPT_NOFOLLOW;
    if (extended) {
        // With FSOPT_ATTR_CMN_EXTENDED, forkattr carries ATTR_CMNEXT_*.
        if (extended & SCAN_EXT_PRIVATESIZE) al.forkattr |= ATTR_CMNEXT_PRIVATESIZE;
        if (extended & SCAN_EXT_FLAGS) al.forkattr |= ATTR_CMNEXT_EXT_FLAGS;
        options |= FSOPT_ATTR_CMN_EXTENDED;
    }

    int count = getattrlistbulk(dirfd, &al, buf, bufsize, options);
    if (count <= 0) return count;
    if (count > max) count = max;  // caller sizes `out` for the buffer; this is only a guard

    char *entry = (char *)buf;
    for (int i = 0; i < count; i++) {
        scan_entry *e = &out[i];
        memset(e, 0, sizeof(*e));
        uint32_t length;
        memcpy(&length, entry, sizeof(length));
        char *cursor = entry + sizeof(uint32_t);

        attribute_set_t returned;
        TAKE(returned, cursor);

        // Without FSOPT_PACK_INVAL_ATTRS only the returned attributes are packed, in bitmap order,
        // except ATTR_CMN_ERROR, which comes right after the returned set (getattrlist(2)).
        if (returned.commonattr & ATTR_CMN_ERROR) TAKE(e->error, cursor);
        if (returned.commonattr & ATTR_CMN_NAME) {
            attrreference_t ref;
            char *base = cursor;
            TAKE(ref, cursor);
            e->name = base + ref.attr_dataoffset;
        }
        if (returned.commonattr & ATTR_CMN_DEVID) TAKE(e->devid, cursor);
        if (returned.commonattr & ATTR_CMN_OBJTYPE) TAKE(e->objtype, cursor);
        if (returned.commonattr & ATTR_CMN_FLAGS) TAKE(e->flags, cursor);
        if (returned.commonattr & ATTR_CMN_FILEID) TAKE(e->fileid, cursor);

        if (returned.dirattr & ATTR_DIR_MOUNTSTATUS) TAKE(e->mountstatus, cursor);
        if (returned.dirattr & ATTR_DIR_ALLOCSIZE) {
            off_t v;
            TAKE(v, cursor);
            e->allocsize = (uint64_t)v;
            e->has_allocsize = 1;
        }

        if (returned.fileattr & ATTR_FILE_LINKCOUNT) {
            TAKE(e->linkcount, cursor);
            e->has_linkcount = 1;
        }
        if (returned.fileattr & ATTR_FILE_ALLOCSIZE) {
            off_t v;
            TAKE(v, cursor);
            e->allocsize = (uint64_t)v;
            e->has_allocsize = 1;
        }

        if (returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) {
            off_t v;
            TAKE(v, cursor);
            e->privatesize = (uint64_t)v;
            e->has_privatesize = 1;
        }
        if (returned.forkattr & ATTR_CMNEXT_EXT_FLAGS) {
            TAKE(e->extflags, cursor);
            e->has_extflags = 1;
        }

        entry += length;
    }
    return count;
}

int scan_disable_materialization(int scope) {
    return setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                          scope == 0 ? IOPOL_SCOPE_PROCESS : IOPOL_SCOPE_THREAD,
                          IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
}

int scan_materialization_policy(int scope) {
    return getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                          scope == 0 ? IOPOL_SCOPE_PROCESS : IOPOL_SCOPE_THREAD);
}
