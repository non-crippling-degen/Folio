#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun clang++ -std=c++17 -ISources/FolioCore/include Tests/AdapterTests.cpp -o .build/adapter-tests
.build/adapter-tests
