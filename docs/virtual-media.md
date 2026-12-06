# Virtual media protocol (CV211)

Notes from the vendor Java client (`JavaClient.jar` V1.0.083, class `product/kn/ac`)
and a probe against a CV211CP with firmware V1.0.081 (build 2025-09-10).

## Transport

- Virtual media runs inside the existing KN session as **raw message sub 7** (raw type 0, sub `00 07`).
  No extra socket and no `kvmbridge` change.
- Integers inside the payload are **big-endian**; the raw header length is little-endian as usual.
- Client → device messages may be wrapped in the channel cipher (raw sub 11) when the DR flag `o` is non-zero.
  On the CV211 the three DR flags (`m`/`n`/`o`, the 12 bytes after the login code) are all 0, so plain sub 7 works.
- Which implementation the vendor client uses depends on product capabilities 2009 (`ac`, this one) / 2012 (`ae`, older).

Payload layout after the `00 07` sub: `cmd, p1, p2, p3, body...`

## Handshake

| Dir | cmd | p1 p2 p3 | Body | Meaning |
|---|---|---|---|---|
| D→C | 7 | 2 0 0 | int id, int 0, name | device list entry, `"On board USB devices"` |
| D→C | 9 | dongle, cfg, 0 | — | VM config. `cfg` bit 3 = enabled. `0x00` before hello |
| C→D | 7 | 0 0 g | int 0, int 2, `"Java Client"` padded to 32 | hello (`ac.b()`), `g` = 0xFF before an id is known |
| D→C | 9 | 0 `0x2d` 0 | — | VM enabled after hello |
| D→C | 7 | 1 0 0xFF | int clientId | client id (`g`), needed for mount |
| D→C | 10 | … | — | status ticks, ignored |

## Mount an image (read-only ISO)

| Dir | cmd | p1 p2 p3 | Body | Meaning |
|---|---|---|---|---|
| C→D | 8 | 0 0 fileId | int 0, int clientId, int bps (2048), int sectors, int mode (0 = read-only), `"Mount Item\0"` | announce the file |
| D→C | 8 | 1 0 0 | int resourceId | file accepted, resource id assigned |
| C→D | 5 | dongle, 0, n (bit 7 = disable high speed) | n × (int resourceId, int mode) | mount |
| D→C | 8 | 2 / 4 … | resourceId, clientId, bps, sectors, name… | mount state echo |
| D→C | 9 | 0 `0x2e` 0 | — | config: mounted |
| D→C | 1 | a b c | int resourceId, int sector, int count | read request (sector = bps units) |
| C→D | 2 | a b c (echo) | int resourceId, ≤512 bytes of data | read reply, split into 512-byte chunks |

Probe result: the target started reading sectors 0, 2, 6, 8, 10 … of a 450-sector test ISO
right after the mount, so the device exposed the drive to the target.

Unmount: C→D cmd 6 `6, dongle, 0, 0`. Verified by mounting again in the same session: the target re-read
the image from sector 0 (26 read requests each time).

Not covered: write (cmd 3/4 = write param/data, for IMG),
cmd 11 (USB redirection / smart card), folder images (Windows-only native library).
