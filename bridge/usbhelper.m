// cv211-usbhelper: the only part that needs root. On connect it kicks the macOS
// mass-storage driver off the CV211 (capture + surrender) so the unprivileged app can
// open the USB interface itself; on disconnect it resets the device so the driver and
// the virtual disk come back. Socket-activated by launchd on 127.0.0.1.
// Protocol: helper writes "OK\n" or "ERR <reason>\n", then holds until the client closes.
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <launch.h>
#include <sys/socket.h>
#include <stdio.h>
#include <unistd.h>

static io_service_t find_device(void) {
  return IOServiceGetMatchingService(kIOMainPortDefault, [IOUSBHostDevice createMatchingDictionaryWithVendorID:@0x0557
      productID:@0x2285 bcdDevice:nil deviceClass:nil deviceSubclass:nil deviceProtocol:nil speed:nil productIDArray:nil]);
}

static IOUSBHostDevice *capture(io_service_t s, NSError **e) {
  // Capture terminates all other drivers/clients of the device (root only).
  return [[IOUSBHostDevice alloc] initWithIOService:s options:IOUSBHostObjectInitOptionsDeviceCapture
                                              queue:nil error:e interestHandler:nil];
}

static void reply(int fd, const char *msg) {
  dprintf(fd, "%s\n", msg);
  fprintf(stderr, "%s\n", msg);
}

int main(void) {
  @autoreleasepool {
    int *fds = NULL; size_t n = 0;
    if (launch_activate_socket("Listeners", &fds, &n) || n == 0) { fprintf(stderr, "not launched by launchd\n"); return 1; }
    int c = accept(fds[0], NULL, NULL);
    if (c < 0) return 1;

    io_service_t s = find_device();
    if (!s) { reply(c, "ERR CV211 not found"); close(c); return 0; }
    NSError *e = nil;
    IOUSBHostDevice *d = capture(s, &e);
    if (!d) { reply(c, [NSString stringWithFormat:@"ERR capture: %@", e.localizedDescription].UTF8String); close(c); IOObjectRelease(s); return 0; }
    usleep(300000);  // let the mass-storage driver finish terminating
    // Give up exclusive ownership without reset/re-match: the interface stays free for the app.
    [d destroyWithOptions:IOUSBHostObjectDestroyOptionsDeviceSurrender];
    reply(c, "OK");

    char b[64];
    while (read(c, b, sizeof b) > 0) {}  // hold until the app disconnects (or dies)
    close(c);

    d = capture(s, &e);  // capture + plain destroy = reset; mass-storage driver re-matches
    [d destroy];
    IOObjectRelease(s);
    fprintf(stderr, "released\n");
  }
  return 0;
}
