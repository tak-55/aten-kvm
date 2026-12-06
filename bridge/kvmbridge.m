// kvmbridge: ATEN CV211 USB <-> localhost TCP bridge (replaces libUsbProxy*Jni).
// The CV211 runs an embedded KVM server on "port 9000". Its USB side is a
// mass-storage (BOT) interface; payload is tunneled with vendor SCSI commands:
//   control : CDB 68 00 <cmd> 00 00 <u32 BE val>   -> 128B reply "UsbProxy,..."
//   tx batch: CDB 6a 02  (data-out)   rx batch: CDB 68 02 (data-in)
// Batch = sequence of frames: [AA|pad<<4|len(20bit)] [link<<16|type] payload pad
//   type 1 open(payload: port<<16), 2 data, 3 window(u32 free bytes), 4 close.
// Runs unprivileged: the root cv211-usbhelper kicks the macOS mass-storage driver
// off the device, then we open the USB interface ourselves via IOUSBHost.
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <launch.h>

#define VID 0x0557
#define PID 0x2285
#define SEG 0x10000      // BusSizeGet()
#define BATCH (SEG - 16)
#define REMOTE_PORT 9000
#define MAXL 16
#define IDLE_SEC 5
#define HELPER_PORT 59211
#define ICE_MODE 0  // Mac lib leaves IceMode at 0
#define CFG 2
#define LISTEN_PORT 59212

static uint8_t ep_out, ep_in;  // cfg n: OUT 0x0e-2(n-1), IN 0x8f-2(n-1)
static IOUSBHostInterface *intf;
static IOUSBHostPipe *pout, *pin;
static uint32_t tag = 1;
static volatile sig_atomic_t quit;
static int verbose;

enum { F_OPEN = 1, F_WIN = 4, F_CLOSE = 8 };
typedef struct {
  int fd, flags, dead, peer;  // peer: client TCP source port (vendor lib sends TcpGetAtt(0x12) here)
  uint8_t up[2 * SEG]; int upn;      // TCP -> device
  uint8_t dn[2 * SEG]; int dnn;      // device -> TCP
} Link;
static Link *L[MAXL];

static void be32(uint8_t *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static uint32_t rd32(const uint8_t *p) { return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

// One bulk transfer. Returns bytes or <0 (-1 stall, -2 other error).
static int bulk(IOUSBHostPipe *p, void *buf, int len) {
  @autoreleasepool {  // called in a tight loop
    // IOUSBHost does not write back into NoCopy buffers: use its own buffer and copy.
    BOOL in = p.endpointAddress & 0x80;
    NSMutableData *d = in ? [NSMutableData dataWithLength:len] : [NSMutableData dataWithBytes:buf length:len];
    NSUInteger n = 0; NSError *e = nil;
    if ([p sendIORequestWithData:d bytesTransferred:&n completionTimeout:2.0 error:&e]) {
      if (in) memcpy(buf, d.bytes, n);
      return (int)n;
    }
    if (e.code == kUSBHostReturnPipeStalled) { [p clearStallWithError:nil]; return -1; }
    if (e.code == kIOReturnTimeout) return -4;
    fprintf(stderr, "bulk: %s\n", e.localizedDescription.UTF8String);
    return -2;
  }
}

// Bulk-only transport. Returns bytes transferred in data phase, or <0.
static int scsi(const uint8_t *cdb, int in, uint8_t *buf, int len) {
  uint8_t cbw[31] = {'U', 'S', 'B', 'C'}, csw[13];
  int got = 0, r;
  memcpy(cbw + 4, &tag, 4); tag++;
  memcpy(cbw + 8, &len, 4);
  cbw[12] = in ? 0x80 : 0; cbw[14] = 16;
  memcpy(cbw + 15, cdb, 16);
  if (bulk(pout, cbw, 31) != 31) return -2;
  if (len) {
    got = bulk(in ? pin : pout, buf, len);
    if (got == -2) return -2;
    if (got == -4) {
      // The device does not reset its IN data toggle on reset/SET_CONFIGURATION, so the first IN
      // packet of a new session is dropped by the host as a duplicate. Collect the CSW (toggles
      // are in sync from then on) and let the caller retry the command.
      bulk(pin, csw, 13);
      return -4;
    }
    if (got < 0) got = 0;  // stalled data phase: status still follows in CSW
    // same toggle loss, other shape: the data packet vanished and the CSW arrived in its place
    if (in && got == 13 && len != 13 && !memcmp(buf, "USBS", 4)) return -4;
  }
  r = bulk(pin, csw, 13);
  if (r == -1) r = bulk(pin, csw, 13);
  if (r == -4) return -4;
  if (r != 13 || memcmp(csw, "USBS", 4)) {
    fprintf(stderr, "bad csw r=%d got=%d: %02x%02x%02x%02x status=%d\n", r, got, csw[0], csw[1], csw[2], csw[3], csw[12]);
    return -3;
  }
  return csw[12] == 0 ? got : -100 - csw[12];
}

static int ctrl(int cmd, uint32_t val, char *out) {
  uint8_t cdb[16] = {0x68, 0, (uint8_t)cmd}, b[129] = {0};
  be32(cdb + 5, val);
  int n = scsi(cdb, 1, b, 128);
  if (n < 0) return n;
  b[n] = 0;
  for (int i = 0; i < n; i++) if (!b[i]) b[i] = ' ';
  strcpy(out, (char *)b);
  return strncmp(out, "UsbProxy,", 9) ? -1 : 0;
}

static int frame(uint8_t *p, int type, int link, const uint8_t *data, int len) {
  int pad = (8 - len % 8) % 8, tot = len + pad + 8;
  be32(p, 0xAA000000u | pad << 20 | tot);
  be32(p + 4, (uint32_t)link << 16 | type);
  if (len) memcpy(p + 8, data, len);
  memset(p + 8 + len, 0, pad);
  return tot;
}

static void link_free(int i) {
  if (!L[i]) return;
  close(L[i]->fd);
  free(L[i]); L[i] = NULL;
  if (verbose) fprintf(stderr, "link %d closed\n", i);
}

static void on_sig(int s) { (void)s; quit = 1; }

static io_service_t devsvc;  // retained IOUSBHostDevice service
static int helper = -1;      // connection to cv211-usbhelper; closing it restores the disk

// Ask the root helper to kick the mass-storage driver off the device.
static int kick(void) {
  helper = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(HELPER_PORT), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  if (connect(helper, (void *)&a, sizeof a)) { perror("usbhelper not installed? connect"); return -1; }
  struct timeval tv = {10, 0};  // launchd serves one helper client at a time: don't hang if it's busy
  setsockopt(helper, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  char line[128] = {0}; int n = 0;
  while (n < (int)sizeof line - 1 && read(helper, line + n, 1) == 1 && line[n] != '\n') n++;
  line[n] = 0;
  if (strcmp(line, "OK")) { fprintf(stderr, "usbhelper: %s\n", line); return -1; }
  return 0;
}

static IOUSBHostInterface *try_open(NSError **e) {
  io_iterator_t it; io_service_t c;
  IOUSBHostInterface *r = nil;
  if (IORegistryEntryGetChildIterator(devsvc, kIOServicePlane, &it) != KERN_SUCCESS) return nil;
  while (!r && (c = IOIteratorNext(it))) {
    // only the new configuration's interface: opening the old one while it terminates blocks in the kernel
    CFNumberRef cv = IORegistryEntryCreateCFProperty(c, CFSTR("bConfigurationValue"), kCFAllocatorDefault, 0);
    int cfgv = cv ? [(__bridge_transfer NSNumber *)cv intValue] : -1;
    if (IOObjectConformsTo(c, "IOUSBHostInterface") && cfgv == CFG)
      r = [[IOUSBHostInterface alloc] initWithIOService:c options:IOUSBHostObjectInitOptionsNone queue:nil error:e interestHandler:nil];
    IOObjectRelease(c);
  }
  IOObjectRelease(it);
  return r;
}

static int usb_open(void) {
  NSError *e = nil;
  if (kick()) return -1;
  // look the device up only after the kick: capturing it may replace the registry entry
  devsvc = IOServiceGetMatchingService(kIOMainPortDefault, [IOUSBHostDevice createMatchingDictionaryWithVendorID:@VID
      productID:@PID bcdDevice:nil deviceClass:nil deviceSubclass:nil deviceProtocol:nil speed:nil productIDArray:nil]);
  if (!devsvc) { fprintf(stderr, "CV211 not found\n"); return -1; }
  // Select the vendor Mac lib's configuration (AtenCfgIdx=2) without re-matching the
  // mass-storage driver; once the helper surrendered the device we may do this unprivileged.
  IOUSBHostDevice *d = [[IOUSBHostDevice alloc] initWithIOService:devsvc options:IOUSBHostObjectInitOptionsNone
                                                            queue:nil error:&e interestHandler:nil];
  BOOL ok = d && [d configureWithValue:CFG matchInterfaces:NO error:&e];
  [d destroyWithOptions:IOUSBHostObjectDestroyOptionsDeviceSurrender];
  if (!ok) { fprintf(stderr, "configure(%d): %s\n", CFG, e.localizedDescription.UTF8String); return -1; }
  for (int t = 0; t < 30 && !intf; t++) { intf = try_open(&e); if (!intf) usleep(100000); }
  if (!intf) { fprintf(stderr, "interface open: %s\n", e ? e.localizedDescription.UTF8String : "not found"); return -1; }
  uint8_t cfg = intf.configurationDescriptor->bConfigurationValue;
  ep_out = 0x0e - 2 * (cfg - 1); ep_in = 0x8f - 2 * (cfg - 1);
  pout = [intf copyPipeWithAddress:ep_out error:&e];
  pin = [intf copyPipeWithAddress:ep_in error:&e];
  if (!pout || !pin) { fprintf(stderr, "pipes: %s\n", e.localizedDescription.UTF8String); return -1; }
  fprintf(stderr, "usb: interface open, configuration %d\n", cfg);
  return 0;
}

static void usb_close(void) {
  char s[160];
  if (pin && pout) ctrl(2, 0, s);  // Stop
  pin = pout = nil;
  [intf destroy]; intf = nil;
  // Back to configuration 1 before the helper resets the device, like the vendor lib's
  // DevClose (set_configuration(1) + reset); resetting while in cfg 2 wedges the firmware.
  if (devsvc) {
    IOUSBHostDevice *d = [[IOUSBHostDevice alloc] initWithIOService:devsvc options:IOUSBHostObjectInitOptionsNone
                                                              queue:nil error:nil interestHandler:nil];
    [d configureWithValue:1 matchInterfaces:NO error:nil];
    [d destroyWithOptions:IOUSBHostObjectDestroyOptionsDeviceSurrender];
  }
  if (helper >= 0) { close(helper); helper = -1; }  // helper resets the device
  if (devsvc) { IOObjectRelease(devsvc); devsvc = 0; }
}

static int usb_start(void) {
  char s[160];
  if (usb_open()) return -1;
  int qr = ctrl(0, 0, s);
  for (int t = 0; t < 3 && qr == -4; t++) qr = ctrl(0, 0, s);  // first IN packet lost to the stale data toggle, see scsi()
  if (qr) { fprintf(stderr, "query failed: %d \"%s\"\n", qr, qr == -1 ? s : ""); return -1; }
  fprintf(stderr, "device: %s\n", s);
  // cmd 3 = IceMode (vendor Linux lib: initUSBService(mode), 1 for ATEN builds; sent before Start)
  int ir = ctrl(3, ICE_MODE, s);
  fprintf(stderr, "icemode: %d %s\n", ir, s);
  if (ctrl(1, SEG, s) || strncmp(s + 9, "StartOk", 7)) { fprintf(stderr, "start failed: %s\n", s); return -1; }
  fprintf(stderr, "start: %s\n", s);
  return 0;
}

int main(int argc, char **argv) {
  int port = argc > 1 ? atoi(argv[1]) : LISTEN_PORT;
  verbose = getenv("KVM_VERBOSE") != NULL;
  struct sigaction sa = {.sa_handler = on_sig};  // no SA_RESTART: blocking calls return EINTR
  sigaction(SIGINT, &sa, NULL); sigaction(SIGTERM, &sa, NULL); signal(SIGPIPE, SIG_IGN);
  pid_t parent = getppid();
  int ls = -1, one = 1;
  int *fds = NULL; size_t nfds = 0;
  int launchd = launch_activate_socket("Listeners", &fds, &nfds) == 0 && nfds > 0;
  if (launchd) ls = fds[0];  // socket-activated: launchd owns 127.0.0.1:<port>
  else {
    ls = socket(AF_INET, SOCK_STREAM, 0);
    setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    if (bind(ls, (void *)&a, sizeof a) || listen(ls, 4)) { perror("bind"); return 1; }
    fprintf(stderr, "listening on 127.0.0.1:%d\n", port);
    printf("READY\n"); fflush(stdout);  // the app waits for this line
  }
  fcntl(ls, F_SETFL, O_NONBLOCK);
  int usb_up = 0;
  time_t idle_since = time(NULL);

  static uint8_t tx[BATCH + 16], rx[BATCH];
  while (!quit && getppid() == parent) {  // exit with the app, even if it was killed
    int nl = 0;
    struct pollfd pf[MAXL + 1] = {{ls, POLLIN, 0}};
    for (int i = 0; i < MAXL; i++) if (L[i]) { pf[1 + i] = (struct pollfd){L[i]->fd, POLLIN | (L[i]->dnn ? POLLOUT : 0), 0}; nl++; }
      else pf[1 + i].fd = -1;
    // ponytail: busy-polls the device every 1ms while a client is connected (vendor lib does the same).
    poll(pf, MAXL + 1, nl ? 1 : 50);

    int c = accept(ls, NULL, NULL);
    if (c >= 0) {
      // round-robin ids: a late close from the device for a just-freed id must not hit a new link
      static int next;
      int i = -1;
      for (int t = 0; t < MAXL && i < 0; t++, next = (next + 1) % MAXL) if (!L[next]) i = next;
      if (i >= 0) next = (i + 1) % MAXL;
      if (i < 0) close(c);
      else {
        fcntl(c, F_SETFL, O_NONBLOCK);
        setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        struct sockaddr_in pa = {0}; socklen_t pl = sizeof pa;
        getpeername(c, (void *)&pa, &pl);
        L[i] = calloc(1, sizeof(Link)); L[i]->fd = c; L[i]->flags = F_OPEN | F_WIN; L[i]->peer = ntohs(pa.sin_port);
        if (verbose) fprintf(stderr, "link %d open (peer port %d)\n", i, L[i]->peer);
      }
    }
    for (int i = 0; i < MAXL; i++) {
      Link *k = L[i];
      if (!k) continue;
      if (k->dnn) {  // flush device data to TCP
        ssize_t w = write(k->fd, k->dn, k->dnn);
        if (w > 0) { memmove(k->dn, k->dn + w, k->dnn - w); k->dnn -= w; k->flags |= F_WIN; }
        else if (w < 0 && errno != EAGAIN) { k->flags |= F_CLOSE; if (verbose) fprintf(stderr, "link %d write: %s\n", i, strerror(errno)); }
      }
      if (!(k->flags & F_CLOSE) && k->upn < (int)sizeof k->up) {
        ssize_t r = read(k->fd, k->up + k->upn, sizeof k->up - k->upn);
        if (r > 0) k->upn += r;
        else if (r == 0 || errno != EAGAIN) { k->flags |= F_CLOSE; if (verbose) fprintf(stderr, "link %d read: %s\n", i, r ? strerror(errno) : "EOF"); }
      }
    }
    int any = 0;
    for (int i = 0; i < MAXL; i++) any |= L[i] != NULL;
    if (any && !usb_up) {
      if (usb_start()) { for (int i = 0; i < MAXL; i++) link_free(i); usb_close(); if (launchd) break; sleep(1); continue; }
      usb_up = 1;
    }
    if (any) idle_since = time(NULL);
    else {  // idle: release the device (disk comes back) and, under launchd, exit until next connect
      if (time(NULL) - idle_since >= IDLE_SEC) {
        if (usb_up) { usb_close(); usb_up = 0; fprintf(stderr, "idle, released device\n"); }
        if (launchd) break;
      }
      continue;
    }

    // re-advertise the receive window periodically: a window sent together with the open
    // frame may arrive before the device-side connection exists (server-speaks-first links)
    static struct timespec lastwin;
    struct timespec now; clock_gettime(CLOCK_MONOTONIC, &now);
    if ((now.tv_sec - lastwin.tv_sec) * 1000 + (now.tv_nsec - lastwin.tv_nsec) / 1000000 >= 200) {
      lastwin = now;
      for (int i = 0; i < MAXL; i++) if (L[i]) L[i]->flags |= F_WIN;
    }

    // build tx batch
    int n = 0;
    for (int i = 0; i < MAXL; i++) {
      Link *k = L[i];
      if (!k) continue;
      uint8_t p[4];
      if (k->flags & F_OPEN) {
        if (BATCH - n < 16) continue;  // no room: retry open (and its data) next batch
        be32(p, REMOTE_PORT << 16 | k->peer); n += frame(tx + n, 1, i, p, 4); k->flags &= ~F_OPEN;
      }
      if (k->flags & F_WIN && BATCH - n >= 16) { be32(p, sizeof k->dn - k->dnn); n += frame(tx + n, 3, i, p, 4); k->flags &= ~F_WIN; }
      int room = BATCH - n - 16;
      if (k->upn && room > 0) {
        int m = k->upn < room ? k->upn : room;
        n += frame(tx + n, 2, i, k->up, m);
        memmove(k->up, k->up + m, k->upn - m); k->upn -= m;
      }
      if (k->flags & F_CLOSE && !k->upn && BATCH - n >= 8) { n += frame(tx + n, 4, i, NULL, 0); k->dead = 1; }
    }
    if (n && n % 512 == 0 && n + 8 <= (int)sizeof tx) n += frame(tx + n, 0, 0, NULL, 0);  // avoid exact packet multiple (vendor UsbTxTail)
    static const uint8_t TXC[16] = {0x6a, 0x02}, RXC[16] = {0x68, 0x02};
    if (n) {
      int r = scsi(TXC, 0, tx, n);
      if (r < 0) fprintf(stderr, "tx err %d\n", r);
      if (verbose) fprintf(stderr, "tx %d\n", n);
    }
    for (int i = 0; i < MAXL; i++) if (L[i] && L[i]->dead) link_free(i);

    int got = scsi(RXC, 1, rx, BATCH);
    static int errs;
    if (got < 0) { fprintf(stderr, "rx err %d\n", got); if (++errs >= 20) break; continue; }  // device gone
    errs = 0;
    for (int o = 0; o + 8 <= got;) {
      uint32_t w0 = rd32(rx + o), w1 = rd32(rx + o + 4);
      int tot = w0 & 0xfffff, pad = (w0 >> 20) & 0xf, len = tot - 8 - pad;
      if ((w0 >> 24) != 0xAA || tot < 8 || pad > tot - 8 || o + tot > got) { fprintf(stderr, "bad frame @%d %08x\n", o, w0); break; }
      int link = w1 >> 16, type = w1 & 0xffff;
      Link *k = link < MAXL ? L[link] : NULL;
      if (verbose && type) fprintf(stderr, "rx link %d type %d len %d\n", link, type, len);
      if (k && type == 2) {
        if (k->dnn + len > (int)sizeof k->dn) fprintf(stderr, "link %d overflow, dropping\n", link);
        else { memcpy(k->dn + k->dnn, rx + o + 8, len); k->dnn += len; }
      } else if (k && (type == 4 || type == 5)) {
        // device closed: acknowledge with our own close frame (sent once pending data is flushed)
        k->flags |= F_CLOSE; shutdown(k->fd, SHUT_RD);
      }
      o += tot;
    }
  }
  for (int i = 0; i < MAXL; i++) link_free(i);
  if (usb_up) usb_close();
  return 0;
}
