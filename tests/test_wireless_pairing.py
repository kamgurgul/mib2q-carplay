#!/usr/bin/env python3
"""Wireless CarPlay pairing (hook/wireless/pairing_oss.c) against an independent client.

The client below is plain Python (standard library only): SRP-6a with Python integers, and
X25519 (RFC 7748), Ed25519 (RFC 8032) and ChaCha20-Poly1305 (RFC 8439) written from the RFCs and
checked against the RFCs' own test vectors first.  The C code uses Monocypher and its own SRP
arithmetic, so a wrong primitive or a protocol mismatch on either side fails an exchange.

It builds the C sources into a shared library with the host compiler (CC, default cc) and drives
them through ctypes: Pair-Setup (methods 0 and 1, with a fake MFi signer), Pair-Verify, the derived
keys, the 1024-byte encrypted records of the control channel over a socket pair (partial reads
and writes included), the persistent store, and the failure answers.
"""
import ctypes
import hashlib
import hmac
import os
import secrets
import socket
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
W = os.path.join(ROOT, 'hook', 'wireless')

# ---------------------------------------------------------------- RFC 8439 ChaCha20-Poly1305
M32 = 0xFFFFFFFF


def _rotl(v, c):
    return ((v << c) & M32) | (v >> (32 - c))


def _qr(s, a, b, c, d):
    s[a] = (s[a] + s[b]) & M32; s[d] = _rotl(s[d] ^ s[a], 16)
    s[c] = (s[c] + s[d]) & M32; s[b] = _rotl(s[b] ^ s[c], 12)
    s[a] = (s[a] + s[b]) & M32; s[d] = _rotl(s[d] ^ s[a], 8)
    s[c] = (s[c] + s[d]) & M32; s[b] = _rotl(s[b] ^ s[c], 7)


def chacha_block(key, counter, nonce):
    s = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
    s += list(struct.unpack('<8I', key)) + [counter] + list(struct.unpack('<3I', nonce))
    w = s[:]
    for _ in range(10):
        _qr(w, 0, 4, 8, 12); _qr(w, 1, 5, 9, 13); _qr(w, 2, 6, 10, 14); _qr(w, 3, 7, 11, 15)
        _qr(w, 0, 5, 10, 15); _qr(w, 1, 6, 11, 12); _qr(w, 2, 7, 8, 13); _qr(w, 3, 4, 9, 14)
    return struct.pack('<16I', *[(a + b) & M32 for a, b in zip(w, s)])


def chacha20(key, counter, nonce, data):
    out = bytearray()
    for i in range(0, len(data), 64):
        block = chacha_block(key, counter + i // 64, nonce)
        out += bytes(x ^ y for x, y in zip(data[i:i + 64], block))
    return bytes(out)


def poly1305(key, msg):
    r = int.from_bytes(key[:16], 'little') & 0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key[16:], 'little')
    p, acc = (1 << 130) - 5, 0
    for i in range(0, len(msg), 16):
        acc = (acc + int.from_bytes(msg[i:i + 16] + b'\x01', 'little')) * r % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, 'little')


def _pad16(x):
    return b'\0' * ((16 - len(x) % 16) % 16)


def aead_seal(key, nonce12, plain, aad=b''):
    ct = chacha20(key, 1, nonce12, plain)
    mac = poly1305(chacha_block(key, 0, nonce12)[:32],
                   aad + _pad16(aad) + ct + _pad16(ct) + struct.pack('<QQ', len(aad), len(ct)))
    return ct, mac


def aead_open(key, nonce12, ct, tag, aad=b''):
    mac = poly1305(chacha_block(key, 0, nonce12)[:32],
                   aad + _pad16(aad) + ct + _pad16(ct) + struct.pack('<QQ', len(aad), len(ct)))
    if not hmac.compare_digest(mac, tag):
        raise ValueError('bad tag')
    return chacha20(key, 1, nonce12, ct)


def n8(nonce8):
    return b'\0\0\0\0' + nonce8


# ---------------------------------------------------------------- RFC 7748 X25519
P25519 = 2 ** 255 - 19


def x25519(k, u):
    k = bytearray(k); k[0] &= 248; k[31] &= 127; k[31] |= 64
    k = int.from_bytes(k, 'little')
    x1 = int.from_bytes(u, 'little') & ((1 << 255) - 1)
    x2, z2, x3, z3, swap = 1, 0, x1, 1, 0
    for t in reversed(range(255)):
        kt = (k >> t) & 1
        if swap ^ kt:
            x2, x3, z2, z3 = x3, x2, z3, z2
        swap = kt
        a, b = (x2 + z2) % P25519, (x2 - z2) % P25519
        aa, bb = a * a % P25519, b * b % P25519
        e = (aa - bb) % P25519
        c, d = (x3 + z3) % P25519, (x3 - z3) % P25519
        da, cb = d * a % P25519, c * b % P25519
        x3, z3 = (da + cb) ** 2 % P25519, x1 * (da - cb) ** 2 % P25519
        x2, z2 = aa * bb % P25519, e * (aa + 121665 * e) % P25519
    if swap:
        x2, z2 = x3, z3
    return (x2 * pow(z2, P25519 - 2, P25519) % P25519).to_bytes(32, 'little')


# ---------------------------------------------------------------- RFC 8032 Ed25519
EP = P25519
ED = -121665 * pow(121666, EP - 2, EP) % EP
EQ = 2 ** 252 + 27742317777372353535851937790883648493


def _padd(P, Q):
    a, b = (P[1] - P[0]) * (Q[1] - Q[0]) % EP, (P[1] + P[0]) * (Q[1] + Q[0]) % EP
    c, d = 2 * P[3] * Q[3] * ED % EP, 2 * P[2] * Q[2] % EP
    e, f, g, h = b - a, d - c, d + c, b + a
    return (e * f, g * h, f * g, e * h)


def _pmul(s, P):
    Q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            Q = _padd(Q, P)
        P = _padd(P, P)
        s >>= 1
    return Q


def _recover_x(y, sign):
    if y >= EP:
        return None
    x2 = (y * y - 1) * pow(ED * y * y + 1, EP - 2, EP)
    if x2 % EP == 0:
        return None if sign else 0
    x = pow(x2, (EP + 3) // 8, EP)
    if (x * x - x2) % EP:
        x = x * pow(2, (EP - 1) // 4, EP) % EP
    if (x * x - x2) % EP:
        return None
    return EP - x if (x & 1) != sign else x


_GY = 4 * pow(5, EP - 2, EP) % EP
_GX = _recover_x(_GY, 0)
G = (_GX, _GY, 1, _GX * _GY % EP)


def _compress(P):
    zi = pow(P[2], EP - 2, EP)
    x, y = P[0] * zi % EP, P[1] * zi % EP
    return (y | ((x & 1) << 255)).to_bytes(32, 'little')


def _decompress(s):
    y = int.from_bytes(s, 'little')
    sign, y = y >> 255, y & ((1 << 255) - 1)
    x = _recover_x(y, sign)
    return None if x is None else (x, y, 1, x * y % EP)


def _expand(seed):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], 'little')
    return (a & ((1 << 254) - 8)) | (1 << 254), h[32:]


def ed_public(seed):
    return _compress(_pmul(_expand(seed)[0], G))


def ed_sign(seed, msg):
    a, prefix = _expand(seed)
    pub = _compress(_pmul(a, G))
    r = int.from_bytes(hashlib.sha512(prefix + msg).digest(), 'little') % EQ
    R = _compress(_pmul(r, G))
    h = int.from_bytes(hashlib.sha512(R + pub + msg).digest(), 'little') % EQ
    return R + ((r + h * a) % EQ).to_bytes(32, 'little')


def ed_verify(pub, msg, sig):
    A, R = _decompress(pub), _decompress(sig[:32])
    s = int.from_bytes(sig[32:], 'little')
    if A is None or R is None or s >= EQ:
        return False
    h = int.from_bytes(hashlib.sha512(sig[:32] + pub + msg).digest(), 'little') % EQ
    sB, rhs = _pmul(s, G), _padd(R, _pmul(h, A))
    return (sB[0] * rhs[2] - rhs[0] * sB[2]) % EP == 0 and (sB[1] * rhs[2] - rhs[1] * sB[2]) % EP == 0


# ---------------------------------------------------------------- HKDF, TLV8, SRP
def hkdf(ikm, salt, info, length=32):
    prk = hmac.new(salt, ikm, hashlib.sha512).digest()
    out, block, i = b'', b'', 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([i]), hashlib.sha512).digest()
        out, i = out + block, i + 1
    return out[:length]


def tlv(*items):
    out = bytearray()
    for t, v in items:
        if isinstance(v, int):
            v = bytes([v])
        v = bytes(v)
        while True:
            out += bytes([t, min(len(v), 255)]) + v[:255]
            v = v[255:]
            if not v:
                break
    return bytes(out)


def untlv(data):
    """First item of each type; an item of 255 bytes continues in the next one of its type."""
    items, i, last, last_len = {}, 0, None, 0
    while i < len(data):
        t, n = data[i], data[i + 1]
        value = data[i + 2:i + 2 + n]
        if t == last and last_len == 255:
            items[t] += value
        elif t not in items:
            items[t] = value
        last, last_len, i = t, n, i + 2 + n
    return items


def H(*parts):
    return hashlib.sha512(b''.join(parts)).digest()


def rfc3526_3072():
    """2^3072 - 2^3008 - 1 + 2^64 * (floor(2^2942 pi) + 1690314), pi by Machin's formula."""
    def atan_inv(x, bits):
        total = term = (1 << bits) // x
        n, sign = 1, -1
        while term:
            term //= x * x
            total += sign * (term // (2 * n + 1))
            sign, n = -sign, n + 1
        return total
    guard = 64
    pi = (16 * atan_inv(5, 2942 + guard) - 4 * atan_inv(239, 2942 + guard)) >> guard
    return 2 ** 3072 - 2 ** 3008 - 1 + 2 ** 64 * (pi + 1690314)


N = rfc3526_3072()
NB = N.to_bytes(384, 'big')
SRP_G = 5


class SrpClient:
    def __init__(self, salt, B, code=b'3939'):
        self.a = secrets.randbits(256)
        self.A = pow(SRP_G, self.a, N)
        Ab, Bb = self.A.to_bytes(384, 'big'), B
        k = int.from_bytes(H(NB, SRP_G.to_bytes(384, 'big')), 'big')
        x = int.from_bytes(H(salt, H(b'Pair-Setup:' + code)), 'big')
        u = int.from_bytes(H(Ab, Bb), 'big')
        Bi = int.from_bytes(B, 'big')
        S = pow((Bi - k * pow(SRP_G, x, N)) % N, self.a + u * x, N)
        self.K = H(S.to_bytes(384, 'big'))
        hng = bytes(a ^ b for a, b in zip(H(NB), H(bytes([SRP_G]))))
        self.M1 = H(hng, H(b'Pair-Setup'), salt, Ab, Bb, self.K)
        self.M2 = H(Ab, self.M1, self.K)
        self.Ab = Ab


# ---------------------------------------------------------------- the C library
class IOVec(ctypes.Structure):
    _fields_ = [('iov_base', ctypes.c_void_p), ('iov_len', ctypes.c_size_t)]


def build(tmp):
    cc = os.environ.get('CC', 'cc')
    fake = os.path.join(tmp, 'libmfifake.so')
    lib = os.path.join(tmp, 'libpairtest.so')
    flags = ['-std=gnu99', '-O1', '-fPIC', '-shared', '-Wall', '-Wextra', '-Werror']
    flags += os.environ.get('SANITIZE', '').split()
    # A sanitizer run preloads its runtime into this interpreter; keep it out of the compiler.
    env = {k: v for k, v in os.environ.items() if k != 'LD_PRELOAD'}
    subprocess.run([cc] + flags + ['-o', fake, os.path.join(ROOT, 'tests', 'wireless_pairing_mfi_fake.c')],
                   check=True, env=env)
    srcs = [os.path.join(W, f) for f in ('pairing_oss.c', 'pairing_crypto.c', 'monocypher/monocypher.c',
                                         'monocypher/monocypher-ed25519.c')]
    subprocess.run([cc] + flags + ['-DCP_PAIR_HOST_TEST', '-o', lib] + srcs + ['-ldl', '-lpthread'],
                   check=True, env=env)
    ctypes.CDLL(fake, mode=ctypes.RTLD_GLOBAL)
    return ctypes.CDLL(lib)


CHECKS = 0


def check(cond, what):
    global CHECKS
    if not cond:
        raise SystemExit('FAIL: ' + what)
    CHECKS += 1


def main():
    # The independent primitives against their RFC vectors.
    check(x25519(bytes.fromhex('a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4'),
                 bytes.fromhex('e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c')).hex() ==
          'c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552', 'RFC 7748 X25519 vector')
    seed = bytes.fromhex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60')
    check(ed_public(seed).hex() == 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
          'RFC 8032 public key')
    sig = ed_sign(seed, b'')
    check(sig.hex() == 'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555'
                       'fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b', 'RFC 8032 signature')
    check(ed_verify(ed_public(seed), b'', sig) and not ed_verify(ed_public(seed), b'x', sig), 'Ed25519 verify')
    key = bytes(range(0x80, 0xa0))
    nonce = bytes.fromhex('070000004041424344454647')
    aad = bytes.fromhex('50515253c0c1c2c3c4c5c6c7')
    plain = (b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the "
             b"future, sunscreen would be it.")
    ct, tag = aead_seal(key, nonce, plain, aad)
    check(tag.hex() == '1ae10b594f09e26a7e902ecbd0600691' and ct[:4].hex() == 'd31a8d34', 'RFC 8439 AEAD vector')
    check(N.bit_length() == 3072 and pow(2, N - 1, N) == 1, 'RFC 3526 3072-bit group')

    tmp = tempfile.mkdtemp(prefix='cp-pair-')
    lib = build(tmp)
    libc = ctypes.CDLL(None)
    vp, sz = ctypes.c_void_p, ctypes.c_size_t
    lib.cp_pair_exchange.argtypes = [vp, ctypes.c_int, ctypes.c_char_p, sz, ctypes.POINTER(vp),
                                     ctypes.POINTER(sz), ctypes.POINTER(ctypes.c_int)]
    lib.cp_pair_store_open.argtypes = [ctypes.c_char_p, ctypes.POINTER(vp)]
    lib.cp_pair_store_close.argtypes = [vp]
    lib.cp_pair_identity.argtypes = [vp, ctypes.c_char_p, ctypes.c_char_p]
    lib.cp_pair_connection_create.argtypes = [vp, ctypes.POINTER(vp)]
    lib.cp_pair_connection_free.argtypes = [vp]
    lib.cp_pair_derive.argtypes = [vp, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p]
    lib.cp_pair_commit.argtypes = [vp, ctypes.c_int]
    lib.cp_pair_is_encrypted.argtypes = [vp]
    lib.cp_pair_read.argtypes = [vp, ctypes.c_char_p, sz, ctypes.POINTER(sz)]
    lib.cp_pair_writev.argtypes = [vp, ctypes.POINTER(ctypes.POINTER(IOVec)), ctypes.POINTER(ctypes.c_int)]
    lib.cp_pair_transport_create.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_char_p, ctypes.POINTER(vp)]
    lib.cp_pair_seal.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, sz, ctypes.c_char_p, sz,
                                 ctypes.c_char_p, ctypes.c_char_p]
    lib.cp_pair_open.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, sz, ctypes.c_char_p, sz,
                                 ctypes.c_char_p, ctypes.c_char_p]
    lib.cp_aead_seal12.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, sz, ctypes.c_char_p, sz,
                                   ctypes.c_char_p, ctypes.c_char_p]
    lib.cp_sha1.argtypes = [ctypes.c_char_p, sz, ctypes.c_char_p]
    lib.cp_srp_modulus.restype = ctypes.POINTER(ctypes.c_ubyte * 384)
    libc.free.argtypes = [vp]
    EWOULDBLOCK = 11 if sys.platform.startswith('linux') else 35

    # C primitives against the same vectors.
    out, ctag = ctypes.create_string_buffer(len(plain)), ctypes.create_string_buffer(16)
    lib.cp_aead_seal12(key, nonce, aad, len(aad), plain, len(plain), out, ctag)
    check(out.raw == ct and ctag.raw == tag, 'C AEAD matches RFC 8439')
    for msg in (b'', b'abc', bytes(range(256)) * 3):
        d = ctypes.create_string_buffer(20)
        lib.cp_sha1(msg, len(msg), d)
        check(d.raw == hashlib.sha1(msg).digest(), 'C SHA-1 len %d' % len(msg))
    check(bytes(lib.cp_srp_modulus().contents) == NB, 'C SRP modulus is the RFC 3526 prime')
    k8, nn = os.urandom(32), os.urandom(8)
    c, t2 = ctypes.create_string_buffer(77), ctypes.create_string_buffer(16)
    lib.cp_pair_seal(k8, nn, b'hdr', 3, b'm' * 77, 77, c, t2)
    check(aead_open(k8, n8(nn), c.raw, t2.raw, b'hdr') == b'm' * 77, 'cp_pair_seal = 64-bit nonce AEAD')
    back = ctypes.create_string_buffer(77)
    check(lib.cp_pair_open(k8, nn, b'hdr', 3, c.raw, 77, t2.raw, back) == 0 and back.raw == b'm' * 77, 'cp_pair_open')
    check(lib.cp_pair_open(k8, nn, b'hdX', 3, c.raw, 77, t2.raw, back) != 0, 'cp_pair_open rejects a bad AAD')

    # Store.
    store_dir = os.path.join(tmp, 'pairing').encode()
    store = vp()
    check(lib.cp_pair_store_open(store_dir, ctypes.byref(store)) == 0, 'store opens')
    acc_id, acc_pk = ctypes.create_string_buffer(253), ctypes.create_string_buffer(32)
    lib.cp_pair_identity(store, acc_id, acc_pk)
    acc_id, acc_pk = acc_id.value, acc_pk.raw
    check(len(acc_id) == 36 and acc_id.count(b'-') == 4, 'identity is a UUID')

    def exchange(conn, verify, body):
        o, n, done = vp(), sz(), ctypes.c_int()
        err = lib.cp_pair_exchange(conn, verify, body, len(body), ctypes.byref(o), ctypes.byref(n),
                                   ctypes.byref(done))
        data = ctypes.string_at(o, n.value) if o.value else b''
        if o.value:
            libc.free(o)
        return err, data, done.value

    def new_conn():
        c = vp()
        check(lib.cp_pair_connection_create(store, ctypes.byref(c)) == 0, 'connection')
        return c

    def pair_setup(method, controller_seed, controller_id, code=b'3939'):
        conn = new_conn()
        err, m2, done = exchange(conn, 0, tlv((6, 1), (0, method)))
        check(err == 0 and not done, 'M1 accepted')
        m2 = untlv(m2)
        check(m2[6] == b'\x02' and len(m2[2]) == 16 and len(m2[3]) == 384, 'M2 salt + B')
        srp = SrpClient(m2[2], m2[3], code)
        err, m4, done = exchange(conn, 0, tlv((6, 3), (3, srp.Ab), (4, srp.M1)))
        m4 = untlv(m4)
        if code != b'3939':
            check(err == 0 and m4.get(6) == b'\x04' and m4.get(7) == b'\x02' and 4 not in m4,
                  'wrong code: M4 carries Authentication error')
            lib.cp_pair_connection_free(conn)
            return None
        check(err == 0 and m4[6] == b'\x04' and m4[4] == srp.M2, 'M4 server proof')
        skey = hkdf(srp.K, b'Pair-Setup-Encrypt-Salt', b'Pair-Setup-Encrypt-Info')
        if method == 1:
            box = m4[5]
            sub = untlv(aead_open(skey, n8(b'PS-Msg04'), box[:-16], box[-16:]))
            digest = hashlib.sha1(hkdf(srp.K, b'MFi-Pair-Setup-Salt', b'MFi-Pair-Setup-Info')).digest()
            check(sub[10][:8] == b'MFISIG--' and sub[10][8:28] == digest, 'MFi signs SHA-1(HKDF(K, MFi))')
            check(sub[9] == bytes((i * 7 + 3) & 255 for i in range(700)), 'MFi certificate (TLV continuation)')
        else:
            check(5 not in m4, 'method 0: no MFi data')
        ltpk = ed_public(controller_seed)
        x = hkdf(srp.K, b'Pair-Setup-Controller-Sign-Salt', b'Pair-Setup-Controller-Sign-Info')
        sub = tlv((1, controller_id), (3, ltpk), (10, ed_sign(controller_seed, x + controller_id + ltpk)))
        ct5, tag5 = aead_seal(skey, n8(b'PS-Msg05'), sub)
        err, m6, done = exchange(conn, 0, tlv((6, 5), (5, ct5 + tag5)))
        check(err == 0 and done == 1, 'M6 completes Setup')
        m6 = untlv(m6)
        sub = untlv(aead_open(skey, n8(b'PS-Msg06'), m6[5][:-16], m6[5][-16:]))
        ax = hkdf(srp.K, b'Pair-Setup-Accessory-Sign-Salt', b'Pair-Setup-Accessory-Sign-Info')
        check(sub[1] == acc_id and sub[3] == acc_pk, 'M6 accessory identity')
        check(ed_verify(acc_pk, ax + acc_id + acc_pk, sub[10]), 'M6 accessory signature')
        lib.cp_pair_connection_free(conn)
        return True

    def pair_verify(controller_seed, controller_id, expect_ok=True):
        conn = new_conn()
        esk = os.urandom(32)
        epk = x25519(esk, (9).to_bytes(32, 'little'))
        err, m2, done = exchange(conn, 1, tlv((6, 1), (3, epk)))
        check(err == 0 and not done, 'verify M1')
        m2 = untlv(m2)
        shared = x25519(esk, m2[3])
        vkey = hkdf(shared, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info')
        sub = untlv(aead_open(vkey, n8(b'PV-Msg02'), m2[5][:-16], m2[5][-16:]))
        check(sub[1] == acc_id and ed_verify(acc_pk, m2[3] + acc_id + epk, sub[10]), 'verify M2 signature')
        sig = ed_sign(controller_seed, epk + controller_id + m2[3])
        ct3, tag3 = aead_seal(vkey, n8(b'PV-Msg03'), tlv((1, controller_id), (10, sig)))
        err, m4, done = exchange(conn, 1, tlv((6, 3), (5, ct3 + tag3)))
        m4 = untlv(m4)
        if not expect_ok:
            check(err == 0 and done == 0 and m4.get(7) == b'\x02', 'unknown controller: Authentication error')
            check(lib.cp_pair_commit(conn, 0) != 0, 'no commit after a failed Verify')
            lib.cp_pair_connection_free(conn)
            return None
        check(err == 0 and done == 1 and m4 == {6: b'\x04'}, 'verify M4')
        return conn, shared

    seed1, id1 = os.urandom(32), b'11111111-2222-3333-4444-555555555555'
    seed2, id2 = os.urandom(32), b'iPhone-two'
    pair_setup(1, seed1, id1)
    pair_setup(0, seed2, id2)
    pair_setup(0, os.urandom(32), b'nobody', code=b'1234')
    pair_verify(os.urandom(32), b'not-paired', expect_ok=False)
    conn, shared = pair_verify(seed1, id1)

    # Derived keys and the control channel.
    for salt, info in ((b'Control-Salt', b'Control-Read-Encryption-Key'), (b'Events-Salt', b'Events-Write-Encryption-Key')):
        kb = ctypes.create_string_buffer(32)
        check(lib.cp_pair_derive(conn, salt, info, kb) == 0 and kb.raw == hkdf(shared, salt, info), 'derive ' + info.decode())
    a, b = socket.socketpair()
    check(lib.cp_pair_commit(conn, a.fileno()) == 0 and lib.cp_pair_is_encrypted(conn) == 1, 'commit')
    phone_write = hkdf(shared, b'Control-Salt', b'Control-Write-Encryption-Key')
    phone_read = hkdf(shared, b'Control-Salt', b'Control-Read-Encryption-Key')

    def records(data, key, start):
        out, count = b'', start
        for i in range(0, len(data), 1024):
            chunk = data[i:i + 1024]
            hdr = struct.pack('<H', len(chunk))
            ct, tg = aead_seal(key, n8(struct.pack('<Q', count)), chunk, hdr)
            out, count = out + hdr + ct + tg, count + 1
        return out, count

    request = b'SETUP rtsp://x RTSP/1.0\r\nCSeq: 1\r\nContent-Length: 3000\r\n\r\n' + os.urandom(3000)
    wire, _ = records(request, phone_write, 0)
    a.setblocking(False)
    got = b''
    buf, n = ctypes.create_string_buffer(700), sz()
    for i in range(0, len(wire), 97):  # trickle it in: partial header, partial record
        b.sendall(wire[i:i + 97])
        while True:
            err = lib.cp_pair_read(conn, buf, 700, ctypes.byref(n))
            if err == EWOULDBLOCK:
                break
            check(err == 0 and n.value > 0, 'read returns data or EWOULDBLOCK (err=%d)' % err)
            got += buf.raw[:n.value]
    check(got == request, 'control channel read (%d bytes in 1024-byte records)' % len(request))

    reply = [b'RTSP/1.0 200 OK\r\n', b'CSeq: 1\r\n\r\n', os.urandom(2500), b'']
    keep = [ctypes.create_string_buffer(x, len(x)) for x in reply]
    arr = (IOVec * len(reply))(*[IOVec(ctypes.cast(k_, vp), len(x)) for k_, x in zip(keep, reply)])
    vec, cnt = ctypes.pointer(arr[0]), ctypes.c_int(len(reply))
    check(lib.cp_pair_writev(conn, ctypes.byref(vec), ctypes.byref(cnt)) == 0 and cnt.value == 0, 'writev')
    raw = b''
    b.setblocking(False)
    try:
        while True:
            chunk = b.recv(65536)
            if not chunk:
                break
            raw += chunk
    except BlockingIOError:
        pass
    plain, count, i = b'', 0, 0
    while i < len(raw):
        ln = struct.unpack('<H', raw[i:i + 2])[0]
        check(ln <= 1024, 'record size')
        plain += aead_open(phone_read, n8(struct.pack('<Q', count)), raw[i + 2:i + 2 + ln],
                           raw[i + 2 + ln:i + 18 + ln], raw[i:i + 2])
        i, count = i + 18 + ln, count + 1
    check(plain == b''.join(reply) and count == 3, 'control channel write (%d records)' % count)

    # A tampered record fails the connection.
    bad, _ = records(b'tamper', phone_write, 2)
    b.sendall(bad[:-1] + bytes([bad[-1] ^ 1]))
    check(lib.cp_pair_read(conn, buf, 700, ctypes.byref(n)) not in (0, EWOULDBLOCK), 'tampered record rejected')
    lib.cp_pair_connection_free(conn)
    a.close(); b.close()

    # Oversized TLV_METHOD (>8 bytes) must be rejected, not silently fall back to method 0.
    conn_bad = vp()
    check(lib.cp_pair_connection_create(store, ctypes.byref(conn_bad)) == 0, 'create bad-method conn')
    bad_m1 = tlv((0x06, b'\x01'), (0x00, b'\x00' * 9))
    op = vp()
    ol = ctypes.c_size_t(0)
    od = ctypes.c_int(0)
    check(lib.cp_pair_exchange(conn_bad, 0, bad_m1, len(bad_m1), ctypes.byref(op), ctypes.byref(ol), ctypes.byref(od)) != 0,
          'oversized TLV_METHOD rejected')
    lib.cp_pair_connection_free(conn_bad)

    # Events transport with explicit keys, and EOF.
    a, b = socket.socketpair()
    rk, wk = os.urandom(32), os.urandom(32)
    ev = vp()
    check(lib.cp_pair_transport_create(a.fileno(), rk, wk, ctypes.byref(ev)) == 0, 'transport_create')
    wire, _ = records(b'event', rk, 0)
    b.sendall(wire)
    b.shutdown(socket.SHUT_WR)
    check(lib.cp_pair_read(ev, buf, 700, ctypes.byref(n)) == 0 and buf.raw[:n.value] == b'event', 'events read')
    check(lib.cp_pair_read(ev, buf, 700, ctypes.byref(n)) == -6753 and n.value == 0, 'end of stream returns kConnectionErr')
    lib.cp_pair_connection_free(ev)
    a.close(); b.close()

    # Persistence: a reopened store keeps the identity and the paired controllers.
    lib.cp_pair_store_close(store)
    store = vp()
    check(lib.cp_pair_store_open(store_dir, ctypes.byref(store)) == 0, 'store reopens')
    id_again, pk_again = ctypes.create_string_buffer(253), ctypes.create_string_buffer(32)
    lib.cp_pair_identity(store, id_again, pk_again)
    check(id_again.value == acc_id and pk_again.raw == acc_pk, 'identity persists')
    conn, _ = pair_verify(seed2, id2)
    lib.cp_pair_connection_free(conn)
    lib.cp_pair_store_close(store)
    print('wireless pairing: %d checks (RFC vectors, Setup method 0/1 + MFi, Verify, records)' % CHECKS)


if __name__ == '__main__':
    main()
