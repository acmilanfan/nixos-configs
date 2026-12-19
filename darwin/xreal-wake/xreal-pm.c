// Root helper used by the XREAL wake daemon on mac-home.
// Talks to IOPMrootDomain's RootDomainUserClient:
//   wake:    kPMSetClamshellSleepState(1), then kPMActivityTickle (selector 10)
//            while still in the original USB-C dark wake (do NOT call
//            kPMSetDisplayPowerOn yet; selector 15 creates a Notification full
//            wake whose queued display hotplug powerd refuses to unblank).
//   tickle:  just the display wake tickles (for testing).
//   release: kPMSetDisplayPowerOn(0) then kPMSetClamshellSleepState(0).
// kPMSetDisplayPowerOn requires root; kPMSetClamshellSleepState sets the
// clamshell sleep-disable bit that lets checkSystemCanSustainFullWake() pass
// on battery with the lid closed. Source: XNU RootDomainUserClient.cpp,
// PowerManagement PMAssertions.c, IOGraphics IODisplayWrangler.cpp.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// iokit/IOKit/pwr_mgt/IOPMLibDefs.h
enum {
    kPMActivityTickle = 10,
    kPMSetClamshellSleepState = 12,
    kPMSetDisplayPowerOn = 15,
};

static io_connect_t
open_root_domain(void)
{
    io_service_t service;
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t kr;

    service = IOServiceGetMatchingService(kIOMainPortDefault,
        IOServiceMatching("IOPMrootDomain"));
    if (service == IO_OBJECT_NULL) {
        fprintf(stderr, "xreal-pm: IOPMrootDomain not found\n");
        return IO_OBJECT_NULL;
    }
    kr = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "xreal-pm: IOServiceOpen failed 0x%x\n", kr);
        return IO_OBJECT_NULL;
    }
    return connection;
}

static kern_return_t
call_scalar(io_connect_t connection, uint32_t selector, uint64_t value)
{
    uint64_t input = value;
    uint32_t output_count = 0;

    return IOConnectCallMethod(connection, selector, &input, 1,
        NULL, 0, NULL, &output_count, NULL, NULL);
}

static kern_return_t
call_noarg(io_connect_t connection, uint32_t selector)
{
    uint32_t output_count = 0;

    return IOConnectCallMethod(connection, selector, NULL, 0,
        NULL, 0, NULL, &output_count, NULL, NULL);
}

// IODisplayWrangler::setProperties(kIORequestIdle=false) clears idle and calls
// activityTickle(0,0). In PMAssertions.c this is used to unblank a display.
static kern_return_t
tickle_display_wrangler(void)
{
    io_registry_entry_t wrangler;
    kern_return_t kr;

    wrangler = IORegistryEntryFromPath(kIOMainPortDefault,
        "IOService:/IOResources/IODisplayWrangler");
    if (wrangler == IO_OBJECT_NULL) {
        fprintf(stderr, "xreal-pm: IODisplayWrangler not found\n");
        return kIOReturnNotFound;
    }
    kr = IORegistryEntrySetCFProperty(wrangler, CFSTR("IORequestIdle"),
        kCFBooleanFalse);
    IOObjectRelease(wrangler);
    return kr;
}

static void
do_tickle(io_connect_t connection)
{
    kern_return_t activity_kr, wrangler_kr;

    activity_kr = call_noarg(connection, kPMActivityTickle);
    wrangler_kr = tickle_display_wrangler();
    printf("xreal-pm tickle: activityTickle=0x%x wranglerTickle=0x%x\n",
        activity_kr, wrangler_kr);
    fflush(stdout);
}

int
main(int argc, char **argv)
{
    int wake, release;
    io_connect_t connection;
    kern_return_t clamshell_kr = KERN_SUCCESS, display_kr = KERN_SUCCESS;
    int ok = 1;

    if (argc != 2 ||
        (strcmp(argv[1], "wake") != 0 &&
         strcmp(argv[1], "release") != 0 &&
         strcmp(argv[1], "tickle") != 0)) {
        fprintf(stderr, "usage: xreal-pm wake|release|tickle\n");
        return 2;
    }
    wake = strcmp(argv[1], "wake") == 0;
    release = strcmp(argv[1], "release") == 0;

    connection = open_root_domain();
    if (connection == IO_OBJECT_NULL) {
        return 1;
    }

    if (wake) {
        kern_return_t activity_kr;
        clamshell_kr = call_scalar(connection, kPMSetClamshellSleepState, 1);
        activity_kr = call_noarg(connection, kPMActivityTickle);
        printf("xreal-pm wake: clamshell(1)=0x%x activityTickle=0x%x displayPowerOn=skipped\n",
            clamshell_kr, activity_kr);
        fflush(stdout);
        ok = (clamshell_kr == KERN_SUCCESS && activity_kr == KERN_SUCCESS);
    } else if (release) {
        display_kr = call_scalar(connection, kPMSetDisplayPowerOn, 0);
        clamshell_kr = call_scalar(connection, kPMSetClamshellSleepState, 0);
        printf("xreal-pm release: clamshell(0)=0x%x displayPowerOn(0)=0x%x\n",
            clamshell_kr, display_kr);
        fflush(stdout);
        ok = (clamshell_kr == KERN_SUCCESS && display_kr == KERN_SUCCESS);
    } else {
        do_tickle(connection);
    }

    IOServiceClose(connection);
    return ok ? 0 : 1;
}
