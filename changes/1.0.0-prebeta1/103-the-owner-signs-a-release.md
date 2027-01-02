<!-- area: Fixes -->
- **The owner can sign a release** (#103). From the first release that GitHub builds, a release has `SHA256SUMS.sig`, the signature of its list of checksums. It shows that the files came from the owner. 1.0.0-beta1 has no signature yet, as we build its files on our own computers. The page [Installation](https://beetlebug.org/tile57/installation/) says how to check one.
