# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# What the release tools of this folder need to know about the project. The
# other files are the same in each project.
set project tile57
set repo beetlebugorg/tile57
# The files that the owner signs beside SHA256SUMS. VERSION stands for the
# version.
set alsoSigned {}
# The whole names of the files of a release, as patterns. The key of the owner
# signs the releases of more than one project, so the names in SHA256SUMS must
# say the project and the version. The processor stands right behind the
# version, so a file of `0.5.0-rc1` is no file of `0.5.0`. dpkg sorts
# `0.5.0~rc1` before `0.5.0`.
proc releaseNames {version} {
    set deb [string map {- ~ . {\.} + {\+}} $version]
    set version [string map {. {\.} + {\+}} $version]
    list "^tile57-$version-(x86_64|aarch64)-(macos|linux-gnu|windows-gnu)\\.(tar\\.gz|zip)\$" "^tile57_${deb}_(amd64|arm64)\\.deb\$"
}
