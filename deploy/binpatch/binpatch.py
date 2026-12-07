# binpatch.py - patch a stock firmware binary of THIS unit by signature, not by offset.
# Runs under M.I.B.'s MicroPython on the head unit and under CPython on a host.
#
#   micropython binpatch.py <name> <stock file> <out file>
#
# Each patch site is found by the stock bytes with their surrounding code (context before
# and after).  Every site must match exactly once, so a build whose code differs is left
# alone instead of being patched in the wrong place.
# Exit 0: <out> written with every site patched.  3: <stock> already carries the patch,
# nothing written.  1: a site did not match exactly once, or I/O failed; nothing written.
# Copyright (c) 2026 LuKa (@LuKa_dev)
#
# From luka-dev/mib2q-carplay-rgi (08502ad), deploy/binpatch/binpatch.py.  This project: only
# the display manager patch (the touch cursor needs it); luka-dev's SI, mcd, audio driver and
# AirPlay decoder patches are not taken.
import sys
try:
    import binascii
except ImportError:
    import ubinascii as binascii


def h(s):
    return binascii.unhexlify(s.replace(' ', ''))


# name -> [(context before, stock bytes, patched bytes, context after)]
PATCHES = {
    # libdm_modMain.so (CGLRenderer::drawDisplayable, BlendMode==1): stock calls
    # glBlendFuncSeparate(GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ZERO, GL_DST_ALPHA),
    # which computes outA = dstA^2 and zeroes HMI alpha over a transparent cursor
    # layer (displayable 97 in dc[78] = {16, 97, 59}), breaking dark translucent
    # HMI popups over hardware video 59.  Patch alpha factors to (GL_ONE,
    # GL_ONE_MINUS_SRC_ALPHA) so outA = srcA + dstA * (1 - srcA) (exact SRC_OVER).
    # MOV R2, #0 ; MOV R3, #772  ->  MOV R2, #1 ; MOVW R3, #771
    'displaymanager': [
        (h('b4 30 9d e5 01 00 53 e3 a3 ff ff 1a 03 00 a0 e1 03 13 00 e3'),
         h('00 20 a0 e3 c1 3f a0 e3'),
         h('01 20 a0 e3 03 33 00 e3'),
         h('')),
    ],
}


def find_once(data, needle):
    """Offset of the only occurrence of needle, or -1 for none or several."""
    first = data.find(needle)
    if first < 0 or data.find(needle, first + 1) >= 0:
        return -1
    return first


def patch(data, sites):
    """(sorted [(offset, bytes)], 0) | (None, 3) already patched | (None, 1) no unique match."""
    edits, done = [], 0
    for pre, old, new, post in sites:
        at = find_once(data, pre + old + post)
        if at >= 0:
            edits.append((at + len(pre), new))
        elif find_once(data, pre + new + post) >= 0:
            done += 1
        else:
            return None, 1
    if done == len(sites):
        return None, 3
    if done:
        return None, 1          # half patched: not ours to finish
    return sorted(edits), 0


def main(argv):
    if len(argv) != 4 or argv[1] not in PATCHES:
        print('usage: binpatch.py <%s> <stock file> <out file>' % '|'.join(PATCHES))
        return 1
    try:
        with open(argv[2], 'rb') as f:
            data = f.read()
    except OSError as e:
        print('binpatch: cannot read %s: %s' % (argv[2], e))
        return 1
    edits, rc = patch(data, PATCHES[argv[1]])
    if rc == 3:
        print('binpatch: %s already patched' % argv[2])
        return 3
    if rc != 0:
        print('binpatch: %s does not match the %s patch sites - left unchanged' % (argv[2], argv[1]))
        return 1
    out = bytearray(data)
    for at, new in edits:
        out[at:at + len(new)] = new
    try:
        with open(argv[3], 'wb') as f:
            f.write(out)
    except OSError as e:
        print('binpatch: cannot write %s: %s' % (argv[3], e))
        return 1
    print('binpatch: %s patched (%d site(s))' % (argv[1], len(edits)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
