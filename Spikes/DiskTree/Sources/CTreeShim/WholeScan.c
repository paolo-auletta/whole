// Copy of WholeKit's disk scanner shim (Packages/WholeKit/Sources/CWholeShims/WholeScan.c) for the disk tree spike.

#include "WholeScan.h"

#include <errno.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/vnode.h>
#include <unistd.h>

#define CMN_ATTRS (ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS | \
                   ATTR_CMN_FILEID)
#define DIR_ATTRS (ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
#define FILE_ATTRS (ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)

// The smallest packed entry: its length, the returned set and the name reference. Bounds the entry count.
#define MIN_ENTRY_SIZE (sizeof(uint32_t) + sizeof(attribute_set_t) + sizeof(attrreference_t))

size_t whole_scan_max_entries(size_t bufsize) { return bufsize / MIN_ENTRY_SIZE; }

static void make_attrlist(struct attrlist *al, uint64_t *options, uint32_t scan_options, bool bulk) {
    memset(al, 0, sizeof(*al));
    al->bitmapcount = ATTR_BIT_MAP_COUNT;
    // ATTR_CMN_ERROR is only valid for getattrlistbulk.
    al->commonattr = CMN_ATTRS | (bulk ? ATTR_CMN_ERROR : 0);
    al->dirattr = DIR_ATTRS;
    al->fileattr = FILE_ATTRS;
    // With FSOPT_ATTR_CMN_EXTENDED, forkattr carries ATTR_CMNEXT_*. EXT_FLAGS is nearly free (DISK-SCAN.md).
    al->forkattr = ATTR_CMNEXT_EXT_FLAGS | ((scan_options & WHOLE_SCAN_PRIVATE_SIZE) ? ATTR_CMNEXT_PRIVATESIZE : 0);
    *options = FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED;
}

// Reads `sizeof(dst)` bytes at the cursor and advances it, failing when that would pass `end`. Attributes are only
// 4-byte aligned, so values go through memcpy.
#define TAKE(dst)                                                   \
    do {                                                            \
        if ((size_t)(end - cursor) < sizeof(dst)) return false;     \
        memcpy(&(dst), cursor, sizeof(dst));                        \
        cursor += sizeof(dst);                                      \
    } while (0)

// Decodes one packed entry that starts at `entry` and must end by `limit`. Sets `*length` to its packed length.
static bool decode(const char *entry, const char *limit, WholeScanEntry *e, uint32_t *length) {
    memset(e, 0, sizeof(*e));
    if ((size_t)(limit - entry) < sizeof(uint32_t)) return false;
    memcpy(length, entry, sizeof(*length));
    if (*length < sizeof(uint32_t) || *length > (size_t)(limit - entry)) return false;
    const char *end = entry + *length;
    const char *cursor = entry + sizeof(uint32_t);

    attribute_set_t returned;
    TAKE(returned);
    // Without FSOPT_PACK_INVAL_ATTRS only the returned attributes are packed, in bitmap order, except ATTR_CMN_ERROR,
    // which comes right after the returned set (getattrlist(2)).
    if (returned.commonattr & ATTR_CMN_ERROR) TAKE(e->error);
    if (returned.commonattr & ATTR_CMN_NAME) {
        attrreference_t ref;
        const char *base = cursor;
        TAKE(ref);
        // The name must lie inside this entry and be NUL-terminated there. Checked as integers before forming a pointer.
        if (ref.attr_dataoffset < 0 || ref.attr_length == 0) return false;
        size_t room = (size_t)(end - base), offset = (size_t)ref.attr_dataoffset;
        if (offset >= room || room - offset < ref.attr_length) return false;
        const char *name = base + offset;
        if (name[ref.attr_length - 1] != '\0') return false;
        e->name = name;
    }
    if (returned.commonattr & ATTR_CMN_DEVID) TAKE(e->devid);
    if (returned.commonattr & ATTR_CMN_OBJTYPE) TAKE(e->objtype);
    if (returned.commonattr & ATTR_CMN_FLAGS) TAKE(e->flags);
    if (returned.commonattr & ATTR_CMN_FILEID) TAKE(e->fileid);

    if (returned.dirattr & ATTR_DIR_MOUNTSTATUS) TAKE(e->mountstatus);
    if (returned.dirattr & ATTR_DIR_ALLOCSIZE) {
        off_t v;
        TAKE(v);
        e->allocsize = v > 0 ? (uint64_t)v : 0;
    }

    if (returned.fileattr & ATTR_FILE_LINKCOUNT) TAKE(e->linkcount);
    if (returned.fileattr & ATTR_FILE_ALLOCSIZE) {
        off_t v;
        TAKE(v);
        e->allocsize = v > 0 ? (uint64_t)v : 0;
    }
    if (returned.fileattr & ATTR_FILE_DATALENGTH) {
        off_t v;
        TAKE(v);
        e->datalength = v > 0 ? (uint64_t)v : 0;
    }

    if (returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) {
        off_t v;
        TAKE(v);
        e->privatesize = v > 0 ? (uint64_t)v : 0;
        e->has_privatesize = true;
    }
    if (returned.forkattr & ATTR_CMNEXT_EXT_FLAGS) TAKE(e->extflags);

    // Without these the entry can't be placed or counted: a missing volume or file id would look like another volume
    // or merge unrelated hard links, and a missing size would count as zero.
    const attrgroup_t common = ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
    e->complete = (returned.commonattr & common) == common;
    if (e->complete && e->objtype == VDIR) {
        e->complete = (returned.dirattr & ATTR_DIR_MOUNTSTATUS) != 0;
    } else if (e->complete && e->objtype == VREG) {
        const attrgroup_t file = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH;
        e->complete = (returned.fileattr & file) == file;
    }
    return true;
}

#undef TAKE

bool whole_scan_decode(const void *entry, size_t size, WholeScanEntry *out) {
    uint32_t length;
    return decode((const char *)entry, (const char *)entry + size, out, &length);
}

int whole_scan_read(int dirfd, void *buf, size_t bufsize, WholeScanEntry *out, uint32_t options) {
    struct attrlist al;
    uint64_t fsoptions;
    make_attrlist(&al, &fsoptions, options, true);
    int count = getattrlistbulk(dirfd, &al, buf, bufsize, fsoptions);
    if (count <= 0) return count;
    if ((size_t)count > whole_scan_max_entries(bufsize)) {
        errno = EIO;
        return -1;
    }
    const char *entry = (const char *)buf;
    const char *limit = (const char *)buf + bufsize;
    for (int i = 0; i < count; i++) {
        uint32_t length;
        if (!decode(entry, limit, &out[i], &length)) {
            errno = EIO;
            return -1;
        }
        entry += length;
    }
    return count;
}

int whole_scan_stat(const char *path, void *buf, size_t bufsize, WholeScanEntry *out, uint32_t options) {
    struct attrlist al;
    uint64_t fsoptions;
    make_attrlist(&al, &fsoptions, options, false);
    // FSOPT_NOFOLLOW_ANY: no symlink in any component, not even the folders leading to the path.
    fsoptions |= FSOPT_NOFOLLOW_ANY;
    if (getattrlist(path, &al, buf, bufsize, (unsigned int)fsoptions) != 0) return -1;
    uint32_t length;
    if (!decode((const char *)buf, (const char *)buf + bufsize, out, &length)) {
        errno = EIO;
        return -1;
    }
    out->name = NULL;
    return 0;
}

bool whole_scan_disable_materialization(void) {
    if (setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF) != 0)
        return false;
    return getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) ==
           IOPOL_MATERIALIZE_DATALESS_FILES_OFF;
}
