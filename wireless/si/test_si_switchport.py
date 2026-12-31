#!/usr/bin/env python3
"""Host test of the failed-switch USB fallback in si_wireless_patcher.py.

The model holds only the code around the patched sites. Set SI_STOCK_IMAGES to
name=path pairs separated by ':' to also patch real stock binaries.
"""
import os
import struct
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'deploy/binpatch'))
import si_wireless_patcher as p

REARM, SP, STOP, OPENER, SWITCH, SIZE = 0x100, 0x400, 0x900, 0xa00, 0xb00, 0xc00
FLAG_GOT = 0x1234


def bl(at, target):
    return struct.pack('<I', 0xEB000000 | (((target - at - 8) >> 2) & 0xFFFFFF))


def model():
    raw = bytearray(SIZE)

    def put(at, data):
        raw[at:at + len(data)] = data

    put(REARM - 20, p.REARM_FLAG_GUARD)
    put(REARM - 12, struct.pack('<I', 0x159F3000 | 0x100) + p.REARM_FLAG_OLD_TAIL)
    put(REARM - 12 + 8 + 0x100, struct.pack('<I', FLAG_GOT))
    put(REARM, p.REARM_PRE + p.REARM_OLD + p.REARM_POST)
    put(SP, p.SWITCHPORT_ANCHOR)
    for rel, data in p.SWITCHPORT_GUARDS:
        put(SP + rel, data)
    for rel in p.SWITCHPORT_BLS:
        put(SP + rel, bl(SP + rel, SWITCH))
    put(SP + 0x064, bl(SP + 0x064, STOP))
    setup = SP + p.SWITCHPORT_SETUP_REL
    put(setup, struct.pack('<I', 0xE59F3000 | 0x300) + p.SWITCHPORT_SETUP_OLD_TAIL)
    put(setup + 8 + 0x300, struct.pack('<I', FLAG_GOT))
    for rel, old, _ in p.SWITCHPORT_SITES:
        put(SP + rel, old)
    for rel, data in p.SI_STOP_GUARDS:
        put(STOP + rel, data)
    put(STOP + 0x10, bl(STOP + 0x10, OPENER))
    for rel, data in p.SI_OPENER_GUARDS:
        put(OPENER + rel, data)
    return raw


def patched(raw, edits):
    out = bytearray(raw)
    for at, data in edits:
        out[at:at + len(data)] = data
    return out


def state(raw):
    result, edits, got = p.resolve_switchport(bytes(raw), REARM)
    assert (result == 'stock') == bool(edits), 'edits only for a stock file'
    assert (got is not None) == (result == 'stock')
    return result, edits


def main():
    stock = model()
    result, edits = state(stock)
    assert result == 'stock', result
    assert len(edits) == len(p.SWITCHPORT_SITES) + 2, 'setup, sites and the flag marker'
    done = patched(stock, edits)
    assert state(done)[0] == 'present', 'patching twice changes nothing'

    # Any file with only some of the edits is refused, whichever they are.
    for i in range(len(edits)):
        assert state(patched(stock, edits[:i] + edits[i + 1:]))[0] == 'partial', 'missing edit %d' % i
        assert state(patched(stock, [edits[i]]))[0] == 'partial', 'lone edit %d' % i

    # A build with different code keeps the plain re-arm instead of losing wireless.
    def changed(at, data=b'\xff'):
        raw = bytearray(stock)
        raw[at:at + len(data)] = data
        return state(raw)[0]

    for rel, _ in p.SWITCHPORT_GUARDS:
        assert changed(SP + rel) == 'unsupported', 'guard %#x' % rel
    for rel, _, _ in p.SWITCHPORT_SITES:
        assert changed(SP + rel) == 'unsupported', 'site %#x' % rel
    for rel in p.SWITCHPORT_BLS:
        assert changed(SP + rel + 3) == 'unsupported', 'call %#x' % rel
    assert changed(SP) == 'unsupported', 'anchor'
    assert changed(SP + 0x24c, bl(SP + 0x24c, SWITCH + 4)) == 'unsupported', 'other switchPort callee'
    assert changed(SP + 0x064, bl(SP + 0x064, STOP + 4)) == 'unsupported', 'other stop callee'
    assert changed(STOP + 0x10, bl(STOP + 0x10, OPENER + 4)) == 'unsupported', 'other opener callee'
    assert changed(REARM - 20) == 'unsupported', 'flag guard'
    assert changed(REARM - 12 + 8 + 0x100, struct.pack('<I', FLAG_GOT + 4)) == 'unsupported', 'other flag constant'
    assert state(stock[:SP + 0x100])[0] == 'unsupported', 'truncated file'

    images = [pair.split('=', 1) for pair in os.environ.get('SI_STOCK_IMAGES', '').split(':') if pair]
    with tempfile.TemporaryDirectory() as tmp:
        for name, path in images:
            raw = Path(path).read_bytes()
            info, err = p.resolve_si(raw)
            assert info, '%s: %s' % (name, err)
            out = Path(tmp) / name
            rc, res = p.apply_si_stage2(path, str(out))
            assert rc == 0, '%s: %s' % (name, res)
            built = out.read_bytes()
            for at, data in info['switchport_edits']:
                assert built[at:at + len(data)] == data, '%s: edit at %#x missing' % (name, at)
            print('  %s: usb fallback %s, %d edits' % (name, info['switchport'], len(info['switchport_edits'])))
    print('SI failed-switch fallback: stock, repeat, partial, foreign build%s PASS'
          % (', %d stock images' % len(images) if images else ' (no stock images)'))


if __name__ == '__main__':
    main()
