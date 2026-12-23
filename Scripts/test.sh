#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds everything, including the stub core the host tests load, and runs
# the tests.
set -eu
cd "$(dirname "$0")/.."
swift build
swift test
