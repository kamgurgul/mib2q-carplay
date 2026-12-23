#!/usr/bin/env python3
"""Build a host-only GAL geometry candidate for the QSA bench. Never stage it for installation."""
import argparse
import hashlib
from pathlib import Path
import struct
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'deploy/binpatch'))
import binpatch

STOCK = ROOT / 'deploy/deva-ctrl-qc/deva-ctrl-qc.so.stock'
STOCK_SHA = '58dddcabaa94c2fecf989855a6f810ec219926f49669a0ed9482ed629fdc64b9'
# The 8-channel reference also matches the installed driver in capture 002.
PROFILES = {
    6: ('deva', 'e2216037dcecf00040e69aaf84d7c9e3e390ac583849ab7b62f308eed2432b99'),
    8: ('deva_512', '653c49eca6fd92a20bf4f7b66d7634c4c6a13b835b188c9b9bfd5b69a3349d73'),
}
CAPS = struct.Struct('<12I')
DIO = 0xa6e04
GAL = DIO + CAPS.size
STEREO = (0x2b3, 4, 0x80, 48000, 48000, 2, 2, 3072, 3072, 30720, 10, 16)


def candidate(stock, channels):
    if channels not in PROFILES or hashlib.sha256(stock).hexdigest() != STOCK_SHA:
        raise ValueError('unsupported channel count or stock image')
    target, expected = PROFILES[channels]
    edits, status = binpatch.patch(stock, binpatch.PATCHES[target], target)
    if status:
        raise ValueError('CarPlay driver signature mismatch')
    data = bytearray(stock)
    for offset, replacement in edits:
        data[offset:offset + len(replacement)] = replacement
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError('unexpected CarPlay driver')
    fragment = 768 * channels * 4
    wide = (0x2b3, 12, 0x80, 48000, 48000, channels, channels, fragment, fragment, 10 * fragment, 10, 24)
    if (CAPS.unpack_from(data, DIO) != wide or CAPS.unpack_from(data, GAL) != STEREO
            or CAPS.unpack_from(data, GAL + CAPS.size) != STEREO):
        raise ValueError('unexpected device layout')
    # Change only GAL media. The adjacent BCL record is identical in stock.
    CAPS.pack_into(data, GAL, *wide)
    return bytes(data)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channels', type=int, choices=PROFILES)
    channels = parser.parse_args().channels
    result = candidate(STOCK.read_bytes(), channels)
    dest = ROOT / 'build' / ('aa-route-lab-%d' % channels) / 'deva-ctrl-qc.so.bench'
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.read_bytes() != result:
        parser.error('refusing to overwrite an unrelated file')
    if not dest.exists():
        with dest.open('xb') as f:
            f.write(result)
    print('Bench only, no installation:', dest, hashlib.sha256(result).hexdigest())
