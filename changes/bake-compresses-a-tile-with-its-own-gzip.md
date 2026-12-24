<!-- area: Speed -->
- **A bake compresses its tiles in about 45% less time.** tile57 has its own gzip for data that is whole in memory, and no longer uses the one for streams. A bake takes about 10% less time in all. The baked files are the same, byte for byte.
