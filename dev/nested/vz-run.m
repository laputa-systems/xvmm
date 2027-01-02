// vz-run: boots one arm64 Linux VM under Virtualization.framework with nested
// virtualization enabled where the host supports it (macOS 15 or later on an
// M3 or later Apple Silicon Mac). It exists so the arm64 KVM backend can be
// exercised in a nested Linux host; see docs/arm64-kvm.md.
//
// Compile and sign through dev/xvmm-nested.xsh: the launcher needs the
// com.apple.security.virtualization entitlement.
#import <Foundation/Foundation.h>
#import <Virtualization/Virtualization.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void fail(NSString *message) {
    fprintf(stderr, "vz-run: %s\n", message.UTF8String);
    exit(1);
}

static void usage(void) {
    fprintf(stderr,
            "usage: vz-run --kernel IMAGE [--initrd FILE] [--disk FILE]... [--share DIR[:TAG]]...\n"
            "              [--cpus N] [--memory-mib N] [--cmdline STR] [--nested auto|on|off]\n"
            "              [--check]\n");
}

@interface Launcher : NSObject <VZVirtualMachineDelegate>
@end

@implementation Launcher
- (void)guestDidStopVirtualMachine:(VZVirtualMachine *)virtualMachine {
    fprintf(stderr, "vz-run: guest stopped\n");
    exit(0);
}
- (void)virtualMachine:(VZVirtualMachine *)virtualMachine didStopWithError:(NSError *)error {
    fprintf(stderr, "vz-run: stopped with error: %s\n", error.localizedDescription.UTF8String);
    exit(1);
}
@end

static BOOL nestedSupported(void) {
    if ([VZGenericPlatformConfiguration respondsToSelector:@selector(isNestedVirtualizationSupported)]) {
        return [VZGenericPlatformConfiguration isNestedVirtualizationSupported];
    }
    return NO;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *kernel = nil, *initrd = nil, *cmdline = @"console=hvc0";
        NSMutableArray<NSString *> *disks = [NSMutableArray array];
        NSMutableArray<NSString *> *shares = [NSMutableArray array];
        unsigned long cpus = 2, memoryMib = 2048;
        int nested = 0; // 0 auto, 1 on, 2 off
        BOOL check = NO;
        for (int i = 1; i < argc; i++) {
            const char *arg = argv[i];
            const char *value = i + 1 < argc ? argv[i + 1] : NULL;
            if (strcmp(arg, "--check") == 0) { check = YES; continue; }
            if (value == NULL) { usage(); return 2; }
            if (strcmp(arg, "--kernel") == 0) { kernel = @(value); i++; }
            else if (strcmp(arg, "--initrd") == 0) { initrd = @(value); i++; }
            else if (strcmp(arg, "--cmdline") == 0) { cmdline = @(value); i++; }
            else if (strcmp(arg, "--disk") == 0) { [disks addObject:@(value)]; i++; }
            else if (strcmp(arg, "--share") == 0) { [shares addObject:@(value)]; i++; }
            else if (strcmp(arg, "--cpus") == 0) { cpus = strtoul(value, NULL, 10); i++; }
            else if (strcmp(arg, "--memory-mib") == 0) { memoryMib = strtoul(value, NULL, 10); i++; }
            else if (strcmp(arg, "--nested") == 0) {
                if (strcmp(value, "on") == 0) { nested = 1; }
                else if (strcmp(value, "off") == 0) { nested = 2; }
                else if (strcmp(value, "auto") == 0) { nested = 0; }
                else { fail([NSString stringWithFormat:@"--nested takes auto, on or off, not %s", value]); }
                i++;
            } else { usage(); return 2; }
        }
        BOOL supported = nestedSupported();
        if (check) {
            fprintf(stderr, "vz-run: nested supported=%d\n", supported ? 1 : 0);
            return supported ? 0 : 1;
        }
        if (kernel == nil) { usage(); return 2; }
        if (cpus < 1) { fail(@"--cpus must be positive"); }
        if (nested == 1 && !supported) { fail(@"this host does not support nested virtualization"); }

        VZGenericPlatformConfiguration *platform = [[VZGenericPlatformConfiguration alloc] init];
        BOOL enabled = NO;
        if (supported && nested != 2 && [platform respondsToSelector:@selector(setNestedVirtualizationEnabled:)]) {
            platform.nestedVirtualizationEnabled = YES;
            enabled = YES;
        } else if (nested == 1) {
            fail(@"Virtualization.framework exposes no nested virtualization switch on this host");
        }

        VZVirtualMachineConfiguration *config = [[VZVirtualMachineConfiguration alloc] init];
        config.CPUCount = cpus;
        config.memorySize = memoryMib * 1024 * 1024;
        VZLinuxBootLoader *boot = [[VZLinuxBootLoader alloc] initWithKernelURL:[NSURL fileURLWithPath:kernel]];
        if (initrd != nil) { boot.initialRamdiskURL = [NSURL fileURLWithPath:initrd]; }
        boot.commandLine = cmdline;
        config.bootLoader = boot;
        config.platform = platform;

        VZVirtioConsoleDeviceSerialPortConfiguration *serial = [[VZVirtioConsoleDeviceSerialPortConfiguration alloc] init];
        NSFileHandle *input = [[NSFileHandle alloc] initWithFileDescriptor:STDIN_FILENO closeOnDealloc:NO];
        NSFileHandle *output = [[NSFileHandle alloc] initWithFileDescriptor:STDOUT_FILENO closeOnDealloc:NO];
        serial.attachment = [[VZFileHandleSerialPortAttachment alloc] initWithFileHandleForReading:input fileHandleForWriting:output];
        config.serialPorts = @[serial];
        config.entropyDevices = @[[[VZVirtioEntropyDeviceConfiguration alloc] init]];

        NSMutableArray<VZVirtioBlockDeviceConfiguration *> *storage = [NSMutableArray array];
        for (NSString *path in disks) {
            NSError *error = nil;
            VZDiskImageStorageDeviceAttachment *attachment =
                [[VZDiskImageStorageDeviceAttachment alloc] initWithURL:[NSURL fileURLWithPath:path]
                                                               readOnly:NO
                                                            cachingMode:VZDiskImageCachingModeCached
                                                      synchronizationMode:VZDiskImageSynchronizationModeFsync
                                                                  error:&error];
            if (attachment == nil) { fail([NSString stringWithFormat:@"disk %@: %@", path, error.localizedDescription]); }
            [storage addObject:[[VZVirtioBlockDeviceConfiguration alloc] initWithAttachment:attachment]];
        }
        if (storage.count > 0) { config.storageDevices = storage; }

        NSMutableArray<VZVirtioFileSystemDeviceConfiguration *> *directories = [NSMutableArray array];
        for (NSString *spec in shares) {
            NSArray<NSString *> *parts = [spec componentsSeparatedByString:@":"];
            NSString *path = parts[0];
            NSString *tag = parts.count > 1 ? parts[1] : @"hostshare";
            VZSharedDirectory *shared = [[VZSharedDirectory alloc] initWithURL:[NSURL fileURLWithPath:path] readOnly:NO];
            VZVirtioFileSystemDeviceConfiguration *device =
                [[VZVirtioFileSystemDeviceConfiguration alloc] initWithTag:tag];
            device.share = [[VZSingleDirectoryShare alloc] initWithDirectory:shared];
            [directories addObject:device];
        }
        if (directories.count > 0) { config.directorySharingDevices = directories; }

        NSError *error = nil;
        if (![config validateWithError:&error]) {
            fail([NSString stringWithFormat:@"configuration: %@", error.localizedDescription]);
        }
        fprintf(stderr, "vz-run: kernel=%s cpus=%lu memory=%luMiB nested_supported=%d nested_enabled=%d\n",
                kernel.UTF8String, cpus, memoryMib, supported ? 1 : 0, enabled ? 1 : 0);

        signal(SIGPIPE, SIG_IGN);
        Launcher *delegate = [[Launcher alloc] init];
        VZVirtualMachine *vm = [[VZVirtualMachine alloc] initWithConfiguration:config];
        vm.delegate = delegate;
        [vm startWithCompletionHandler:^(NSError *startError) {
            if (startError != nil) {
                fprintf(stderr, "vz-run: start failed: %s\n", startError.localizedDescription.UTF8String);
                exit(1);
            }
            fprintf(stderr, "vz-run: started\n");
        }];
        [[NSRunLoop mainRunLoop] run];
        return 0;
    }
}
