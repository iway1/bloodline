// Puts a freshly built library into memory without dyld.
//
// macOS checks every new library file for about 90 ms the first time dyld opens it. That's more than
// Blood needs to compile a clip. Here the file is only read: its segments are copied into plain memory,
// its pointers are filled in, and its code is made executable. Works for what `blood build --emit cdylib`
// makes on arm64, which is code that needs nothing but libSystem.
//
// Whoever loads a clip runs all of it on one thread, so a thread-local variable is simply a variable.
#pragma once
#include <dlfcn.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/fixup-chains.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
    uint8_t *base, *file;
    size_t size, file_size;
    const struct symtab_command *symbols;
    uint64_t linkedit; // how far a file offset in __LINKEDIT is from the start of the file
} Image;

typedef struct { void *(*find)(void *); uintptr_t key, at; } ThreadVar;

// Clang calls this with the variable in x0 and expects every other register back as it was.
__attribute__((naked)) static void image_thread_var(void) { __asm__("ldr x0, [x0, #16]\n ret"); }

static const char *image_fail(const char *why, char *room, size_t n, const char *what) { snprintf(room, n, "%s%s%s", why, what ? ": " : "", what ? what : ""); return room; }

static void image_close(Image *im) {
    if (im->base) munmap(im->base, im->size);
    free(im->file);
    *im = (Image){0};
}

static void *image_symbol(const Image *im, const char *name) {
    const struct nlist_64 *all = (const void *)(im->file + im->symbols->symoff);
    const char *names = (const char *)im->file + im->symbols->stroff;
    for (uint32_t i = 0; i < im->symbols->nsyms; i++)
        if ((all[i].n_type & N_TYPE) == N_SECT && (all[i].n_type & N_EXT) && names[all[i].n_un.n_strx] == '_' && !strcmp(names + all[i].n_un.n_strx + 1, name))
            return im->base + all[i].n_value;
    return NULL;
}

// Every pointer in the file is a link in a chain that says what belongs there.
static const char *image_fixups(Image *im, const struct linkedit_data_command *cmd, char *room, size_t n) {
    const uint8_t *from = im->file + cmd->dataoff;
    const struct dyld_chained_fixups_header *h = (const void *)from;
    if (h->imports_format != DYLD_CHAINED_IMPORT || h->symbols_format != 0) return image_fail("unknown kind of imports", room, n, NULL);
    const struct dyld_chained_import *imports = (const void *)(from + h->imports_offset);
    const char *names = (const char *)from + h->symbols_offset;
    void **found = calloc(h->imports_count + 1, sizeof *found);
    for (uint32_t i = 0; i < h->imports_count; i++) {
        const char *name = names + imports[i].name_offset;
        if (!strcmp(name, "__tlv_bootstrap")) { found[i] = (void *)image_thread_var; continue; }
        found[i] = dlsym(RTLD_DEFAULT, name + 1);
        if (!found[i] && !imports[i].weak_import) { image_fail("the clip needs something that isn't here", room, n, name + 1); free(found); return room; }
    }
    const struct dyld_chained_starts_in_image *starts = (const void *)(from + h->starts_offset);
    for (uint32_t s = 0; s < starts->seg_count; s++) {
        if (!starts->seg_info_offset[s]) continue;
        const struct dyld_chained_starts_in_segment *seg = (const void *)((const uint8_t *)starts + starts->seg_info_offset[s]);
        if (seg->pointer_format != DYLD_CHAINED_PTR_64 && seg->pointer_format != DYLD_CHAINED_PTR_64_OFFSET) { free(found); return image_fail("unknown kind of pointers", room, n, NULL); }
        for (uint32_t p = 0; p < seg->page_count; p++) {
            if (seg->page_start[p] == DYLD_CHAINED_PTR_START_NONE) continue;
            uint8_t *at = im->base + seg->segment_offset + (uint64_t)p * seg->page_size + seg->page_start[p];
            for (;;) {
                uint64_t raw; memcpy(&raw, at, 8);
                uint64_t next, value;
                if (raw >> 63) {
                    struct dyld_chained_ptr_64_bind b; memcpy(&b, &raw, 8);
                    if (b.ordinal >= h->imports_count) { free(found); return image_fail("a pointer leads nowhere", room, n, NULL); }
                    value = (uint64_t)found[b.ordinal] + b.addend; next = b.next;
                } else {
                    struct dyld_chained_ptr_64_rebase r; memcpy(&r, &raw, 8);
                    value = (uint64_t)im->base + r.target + ((uint64_t)r.high8 << 56); next = r.next; // the file starts at address 0
                }
                memcpy(at, &value, 8);
                if (!next) break;
                at += next * 4;
            }
        }
    }
    free(found);
    return NULL;
}

/// Loads `path`. Answers NULL, or what's wrong, written into `room`.
static const char *image_open(Image *im, const char *path, char *room, size_t n) {
    *im = (Image){0};
    int fd = open(path, O_RDONLY); struct stat st;
    if (fd < 0 || fstat(fd, &st)) { if (fd >= 0) close(fd); return image_fail("can't read", room, n, path); }
    im->file_size = (size_t)st.st_size; im->file = malloc(im->file_size);
    size_t got = 0; ssize_t r;
    while (got < im->file_size && (r = read(fd, im->file + got, im->file_size - got)) > 0) got += (size_t)r;
    close(fd);
    const struct mach_header_64 *mh = (const void *)im->file;
    if (got != im->file_size || got < sizeof *mh || mh->magic != MH_MAGIC_64 || mh->cputype != CPU_TYPE_ARM64) { image_close(im); return image_fail("not an arm64 library", room, n, path); }
    const struct linkedit_data_command *fixups = NULL;
    const uint8_t *c = im->file + sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const void *)c;
        if (lc->cmd == LC_SEGMENT_64) { const struct segment_command_64 *sg = (const void *)c; if (sg->vmaddr + sg->vmsize > im->size) im->size = sg->vmaddr + sg->vmsize; }
        if (lc->cmd == LC_SYMTAB) im->symbols = (const void *)c;
        if (lc->cmd == LC_DYLD_CHAINED_FIXUPS) fixups = (const void *)c;
        c += lc->cmdsize;
    }
    if (!im->symbols || !im->size) { image_close(im); return image_fail("a library without symbols", room, n, path); }
    im->base = mmap(NULL, im->size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (im->base == MAP_FAILED) { im->base = NULL; image_close(im); return image_fail("no memory", room, n, NULL); }
    c = im->file + sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct segment_command_64 *sg = (const void *)c;
        if (sg->cmd == LC_SEGMENT_64) memcpy(im->base + sg->vmaddr, im->file + sg->fileoff, sg->filesize);
        c += sg->cmdsize;
    }
    if (fixups && image_fixups(im, fixups, room, n)) { image_close(im); return room; }
    c = im->file + sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct segment_command_64 *sg = (const void *)c;
        if (sg->cmd == LC_SEGMENT_64) {
            const struct section_64 *se = (const void *)(sg + 1);
            for (uint32_t k = 0; k < sg->nsects; k++) {
                if ((se[k].flags & SECTION_TYPE) == S_THREAD_LOCAL_VARIABLES) {
                    // Each variable knows its place among the thread's variables. Turn that into an address.
                    uint64_t first = 0;
                    for (uint32_t j = 0; j < sg->nsects; j++) {
                        uint32_t type = se[j].flags & SECTION_TYPE;
                        if ((type == S_THREAD_LOCAL_REGULAR || type == S_THREAD_LOCAL_ZEROFILL) && (!first || se[j].addr < first)) first = se[j].addr;
                    }
                    ThreadVar *v = (ThreadVar *)(im->base + se[k].addr);
                    for (uint64_t j = 0; j < se[k].size / sizeof *v; j++) v[j].at += (uintptr_t)im->base + first;
                }
            }
            if (sg->initprot & VM_PROT_EXECUTE) {
                sys_icache_invalidate(im->base + sg->vmaddr, sg->vmsize);
                if (mprotect(im->base + sg->vmaddr, sg->vmsize, PROT_READ | PROT_EXEC)) { image_close(im); return image_fail("macOS won't let the clip's code run", room, n, NULL); }
            }
        }
        c += sg->cmdsize;
    }
    // What has to run once before anything else.
    c = im->file + sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct segment_command_64 *sg = (const void *)c;
        if (sg->cmd == LC_SEGMENT_64) {
            const struct section_64 *se = (const void *)(sg + 1);
            for (uint32_t k = 0; k < sg->nsects; k++) {
                uint32_t type = se[k].flags & SECTION_TYPE;
                if (type == S_MOD_INIT_FUNC_POINTERS) for (uint64_t j = 0; j < se[k].size / 8; j++) ((void (**)(void))(im->base + se[k].addr))[j]();
                if (type == S_INIT_FUNC_OFFSETS) for (uint64_t j = 0; j < se[k].size / 4; j++) ((void (*)(void))(im->base + ((uint32_t *)(im->base + se[k].addr))[j]))();
            }
        }
        c += sg->cmdsize;
    }
    return NULL;
}
