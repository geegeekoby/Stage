#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#import "STMachO.h"
#import <mach-o/loader.h>
#import <mach-o/fat.h>
#import <libkern/OSByteOrder.h>
#include <string.h>
#include <limits.h>

@implementation STMachOInfo
@end

static NSError *STMachOError(NSString *message) {
    return [NSError errorWithDomain:@"Stage.MachO" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

typedef BOOL (^STSliceVisitor)(uint8_t *slice, size_t size, NSString **failure);
typedef BOOL (^STCommandVisitor)(struct load_command *command);

static BOOL STVisitArm64Slices(uint8_t *bytes, size_t length, STSliceVisitor visitor, NSString **failure) {
    if (length < sizeof(struct mach_header_64)) { *failure = @"The file is too small to be an app."; return NO; }
    uint32_t magic = *(uint32_t *)bytes;
    if (magic == MH_MAGIC_64) {
        struct mach_header_64 *header = (struct mach_header_64 *)bytes;
        if (header->cputype != CPU_TYPE_ARM64) { *failure = @"The app has no arm64 code."; return NO; }
        return visitor(bytes, length, failure);
    }
    if (magic == FAT_CIGAM || magic == FAT_CIGAM_64) {
        BOOL is64 = (magic == FAT_CIGAM_64);
        struct fat_header *fat = (struct fat_header *)bytes;
        uint32_t count = OSSwapBigToHostInt32(fat->nfat_arch);
        size_t entrySize = is64 ? sizeof(struct fat_arch_64) : sizeof(struct fat_arch);
        BOOL found = NO;
        for (uint32_t i = 0; i < count; i++) {
            size_t entryOffset = sizeof(struct fat_header) + (size_t)i * entrySize;
            if (entryOffset + entrySize > length) break;
            uint8_t *entry = bytes + entryOffset;
            cpu_type_t cpu;
            uint64_t offset, size;
            if (is64) {
                struct fat_arch_64 *arch = (struct fat_arch_64 *)entry;
                cpu = (cpu_type_t)OSSwapBigToHostInt32((uint32_t)arch->cputype);
                offset = OSSwapBigToHostInt64(arch->offset);
                size = OSSwapBigToHostInt64(arch->size);
            } else {
                struct fat_arch *arch = (struct fat_arch *)entry;
                cpu = (cpu_type_t)OSSwapBigToHostInt32((uint32_t)arch->cputype);
                offset = OSSwapBigToHostInt32(arch->offset);
                size = OSSwapBigToHostInt32(arch->size);
            }
            if (cpu != CPU_TYPE_ARM64 || offset + size > length) continue;
            found = YES;
            if (!visitor(bytes + offset, (size_t)size, failure)) return NO;
        }
        if (!found) { *failure = @"The app has no arm64 code."; return NO; }
        return YES;
    }
    *failure = @"The app's executable isn't a 64-bit Mach-O file.";
    return NO;
}

static BOOL STVisitCommands(uint8_t *slice, size_t size, STCommandVisitor visitor, NSString **failure) {
    struct mach_header_64 *header = (struct mach_header_64 *)slice;
    if (header->magic != MH_MAGIC_64) { *failure = @"Unexpected Mach-O header."; return NO; }
    uint8_t *cursor = slice + sizeof(struct mach_header_64);
    uint8_t *end = cursor + header->sizeofcmds;
    if (end > slice + size) { *failure = @"The app's load commands are damaged."; return NO; }
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(struct load_command) > end) { *failure = @"The app's load commands are damaged."; return NO; }
        struct load_command *command = (struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command) || cursor + command->cmdsize > end) {
            *failure = @"The app's load commands are damaged.";
            return NO;
        }
        if (!visitor(command)) break;
        cursor += command->cmdsize;
    }
    return YES;
}

// Turns one arm64 executable slice into a dylib that dyld will dlopen:
//  - filetype MH_EXECUTE -> MH_DYLIB
//  - the 4 GB __PAGEZERO shrinks to one page just below __TEXT
//  - LC_LOAD_DYLINKER (executables only) is rewritten in place as LC_ID_DYLIB
//  - @executable_path rpaths become @loader_path, because inside Stage
//    @executable_path would point at Stage itself
static BOOL STPatchSlice(uint8_t *slice, size_t size, uint16_t tag, NSString **failure) {
    struct mach_header_64 *header = (struct mach_header_64 *)slice;
    __block struct segment_command_64 *pageZero = NULL;
    __block uint64_t textAddress = 0;
    __block struct load_command *dylinker = NULL;
    __block BOOL hasIdentity = NO;
    __block BOOL encrypted = NO;
    NSMutableArray<NSValue *> *rpaths = [NSMutableArray array];
    BOOL walked = STVisitCommands(slice, size, ^BOOL(struct load_command *command) {
        switch (command->cmd) {
            case LC_SEGMENT_64: {
                struct segment_command_64 *segment = (struct segment_command_64 *)command;
                if (strncmp(segment->segname, SEG_PAGEZERO, sizeof(segment->segname)) == 0) pageZero = segment;
                else if (strncmp(segment->segname, SEG_TEXT, sizeof(segment->segname)) == 0) textAddress = segment->vmaddr;
                break;
            }
            case LC_LOAD_DYLINKER: dylinker = command; break;
            case LC_ID_DYLIB: hasIdentity = YES; break;
            case LC_RPATH: [rpaths addObject:[NSValue valueWithPointer:command]]; break;
            case LC_ENCRYPTION_INFO_64:
                if (((struct encryption_info_command_64 *)command)->cryptid != 0) encrypted = YES;
                break;
            default: break;
        }
        return YES;
    }, failure);
    if (!walked) return NO;
    if (encrypted) { *failure = @"This IPA is still encrypted. Stage needs a decrypted IPA."; return NO; }
    if (header->filetype == MH_DYLIB && hasIdentity) return YES;
    if (header->filetype != MH_EXECUTE) { *failure = @"The app's executable isn't a normal app binary."; return NO; }
    if (!dylinker || dylinker->cmdsize < sizeof(struct dylib_command) + 8) {
        *failure = @"There's no room to turn this app into a loadable library.";
        return NO;
    }

    header->filetype = MH_DYLIB;
    header->flags |= MH_NO_REEXPORTED_DYLIBS;
    // A dylib must not carry MH_PIE. LiveContainer clears it in the same step;
    // leaving it set makes iOS refuse the library with "code signature invalid".
    header->flags &= ~MH_PIE;

    if (pageZero && textAddress >= 0x4000) {
        pageZero->vmaddr = textAddress - 0x4000;
        pageZero->vmsize = 0x4000;
    }

    uint32_t commandSize = dylinker->cmdsize;
    memset(dylinker, 0, commandSize);
    struct dylib_command *identity = (struct dylib_command *)dylinker;
    identity->cmd = LC_ID_DYLIB;
    identity->cmdsize = commandSize;
    identity->dylib.name.offset = sizeof(struct dylib_command);
    identity->dylib.timestamp = 2;
    identity->dylib.current_version = 0x10000;
    identity->dylib.compatibility_version = 0x10000;
    snprintf((char *)identity + sizeof(struct dylib_command), commandSize - sizeof(struct dylib_command), "@s/%04x", tag);

    static const char executablePrefix[] = "@executable_path";
    for (NSValue *value in rpaths) {
        struct rpath_command *rpath = (struct rpath_command *)value.pointerValue;
        if (rpath->path.offset >= rpath->cmdsize) continue;
        char *string = (char *)rpath + rpath->path.offset;
        size_t room = rpath->cmdsize - rpath->path.offset;
        if (strncmp(string, executablePrefix, sizeof(executablePrefix) - 1) != 0) continue;
        char rewritten[PATH_MAX];
        snprintf(rewritten, sizeof(rewritten), "@loader_path%s", string + sizeof(executablePrefix) - 1);
        memset(string, 0, room);
        strlcpy(string, rewritten, room);
    }
    return YES;
}

@implementation STMachO

+ (STMachOInfo *)inspectExecutableAtPath:(NSString *)path error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:error];
    if (!data) return nil;
    __block BOOL encrypted = NO;
    __block BOOL patched = NO;
    NSString *failure = nil;
    uint8_t *bytes = (uint8_t *)data.bytes;
    BOOL ok = STVisitArm64Slices(bytes, data.length, ^BOOL(uint8_t *slice, size_t size, NSString **sliceFailure) {
        struct mach_header_64 *header = (struct mach_header_64 *)slice;
        if (header->filetype == MH_DYLIB) patched = YES;
        return STVisitCommands(slice, size, ^BOOL(struct load_command *command) {
            if (command->cmd == LC_ENCRYPTION_INFO_64 && ((struct encryption_info_command_64 *)command)->cryptid != 0) encrypted = YES;
            return YES;
        }, sliceFailure);
    }, &failure);
    if (!ok) {
        if (error) *error = STMachOError(failure ?: @"Couldn't read the app.");
        return nil;
    }
    STMachOInfo *info = [STMachOInfo new];
    info.encrypted = encrypted;
    info.alreadyPatched = patched;
    static const char needle[] = "_UIApplicationMain";
    info.importsUIApplicationMain = memmem(bytes, data.length, needle, sizeof(needle)) != NULL;
    static const char swiftUINeedle[] = "_$s7SwiftUI3AppPAAE4mainyyFZ";
    info.importsSwiftUIAppMain = memmem(bytes, data.length, swiftUINeedle, sizeof(swiftUINeedle)) != NULL;
    return info;
}

+ (BOOL)patchExecutableAtPath:(NSString *)path error:(NSError **)error {
    // Patched in place through a shared memory map, so even a huge executable
    // never has to be copied into RAM.
    int fd = open(path.fileSystemRepresentation, O_RDWR);
    if (fd < 0) {
        if (error) *error = STMachOError(@"Couldn't open the app's executable.");
        return NO;
    }
    struct stat info;
    if (fstat(fd, &info) != 0 || info.st_size <= 0) {
        close(fd);
        if (error) *error = STMachOError(@"Couldn't read the app's executable.");
        return NO;
    }
    size_t size = (size_t)info.st_size;
    void *map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        close(fd);
        if (error) *error = STMachOError(@"Couldn't map the app's executable.");
        return NO;
    }
    NSString *failure = nil;
    uint16_t tag = (uint16_t)(path.hash & 0xffff);
    BOOL ok = STVisitArm64Slices((uint8_t *)map, size, ^BOOL(uint8_t *slice, size_t sliceSize, NSString **sliceFailure) {
        return STPatchSlice(slice, sliceSize, tag, sliceFailure);
    }, &failure);
    msync(map, size, MS_SYNC);
    munmap(map, size);
    close(fd);
    if (!ok && error) *error = STMachOError(failure ?: @"Couldn't patch the app.");
    return ok;
}

@end
