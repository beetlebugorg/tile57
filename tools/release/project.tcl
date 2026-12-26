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
# The start of each file name of a release. The key of the owner signs the
# releases of more than one project, so the names in SHA256SUMS must say the
# project and the version. dpkg sorts `0.5.0~rc1` before `0.5.0`.
proc releaseNames {version} { list tile57-$version- tile57_[string map {- ~} $version]_ }
