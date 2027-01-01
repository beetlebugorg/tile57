<!-- area: Speed -->
- **A large set of prepared charts opens much sooner from a cold disk.** Some disks ask the system to read far ahead, a USB disk on a Raspberry Pi 5 up to 64 MB. One look at the start of a prepared chart then read the whole file, so a start read 10 GB for 7,236 charts. Now tile57 names the pieces that it needs, and only those are read. The tiles are the same, byte for byte.
