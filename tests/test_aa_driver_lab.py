"""Offline geometry regressions for the two GAL bench images."""
import hashlib
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import build_aa_driver_lab as lab


class DriverLabTest(unittest.TestCase):
    def test_exact_images(self):
        stock = lab.STOCK.read_bytes()
        for channels, sha in [(6, 'bdd2c46c89671d7bd09873bf28ec2e179e3c8fb955296db33549edab3c602730'),
                              (8, '12d60aba27b68b00cf392bac891e377edefa7d08850616b31cc2632a274bb039')]:
            data = lab.candidate(stock, channels)
            self.assertEqual(hashlib.sha256(data).hexdigest(), sha)
            size = 768 * channels * 4
            self.assertEqual(lab.CAPS.unpack_from(data, lab.GAL),
                             (0x2b3, 12, 0x80, 48000, 48000, channels, channels, size, size, size * 10, 10, 24))
            end = lab.GAL + lab.CAPS.size
            restored = data[:lab.GAL] + stock[lab.GAL:end] + data[end:]
            self.assertEqual(hashlib.sha256(restored).hexdigest(), lab.PROFILES[channels][1])
            self.assertRaises(ValueError, lab.candidate, restored, channels)
            self.assertRaises(ValueError, lab.candidate, data, channels)

    def test_installer_profile(self):
        stock = lab.STOCK.read_bytes()
        wide = lab.candidate(stock, 8)
        end = lab.GAL + lab.CAPS.size
        installed = wide[:lab.GAL] + stock[lab.GAL:end] + wide[end:]
        sites = lab.binpatch.PATCHES['gal_512']
        self.assertEqual(lab.binpatch.patch(installed, sites), ([(lab.GAL, wide[lab.GAL:end])], 0))
        self.assertEqual(lab.binpatch.patch(wide, sites), (None, 3))
        for bad in [stock, lab.candidate(stock, 6), installed + installed]:
            self.assertEqual(lab.binpatch.patch(bad, sites), (None, 1))
        for offset in [lab.DIO, lab.GAL, end]:
            bad = bytearray(installed)
            bad[offset] ^= 1
            self.assertEqual(lab.binpatch.patch(bad, sites), (None, 1))

    def test_reject(self):
        stock = lab.STOCK.read_bytes()
        self.assertRaises(ValueError, lab.candidate, stock, 7)
        for offset in (0, lab.DIO, lab.GAL, lab.GAL + 48, len(stock) - 1):
            changed = bytearray(stock)
            changed[offset] ^= 1
            self.assertRaises(ValueError, lab.candidate, changed, 8)


if __name__ == '__main__':
    unittest.main()
