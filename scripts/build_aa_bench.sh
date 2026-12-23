#!/bin/bash
# Host-only artifacts for the QSA emulator. Never stage a driver under mods/.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$#" == 1 && ( "$1" == 6 || "$1" == 8 ) ]] || { echo "usage: $0 6|8"; exit 2; }
python3 -I scripts/build_aa_driver_lab.py "$1"
docker run --rm --platform linux/amd64 --network=none -v "$PWD:/src" -w /src \
    -e CHANNELS="$1" qnx65-armv7-toolchain:latest bash -c '
    set -e
    export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
    export QNX_HOST=/opt/qnx650/host/linux/x86 QNX_TARGET=/opt/qnx650/target/qnx6
    arm-unknown-nto-qnx6.5.0eabi-gcc -std=gnu99 -O2 -Wall -Wextra -Werror \
        tools/aa-lab/gal_probe.c -lasound -o /tmp/gal_probe
    cp /tmp/gal_probe "build/aa-route-lab-$CHANNELS/gal_probe"
'
