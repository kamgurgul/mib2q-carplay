"""A small synthetic MHI2Q unit and M.I.B. card for the installer power-cut test.

No firmware file is needed: every stock binary is a few bytes that the simulated patchers in
mp.py recognize. The shell scripts and their text patches and the file handling of wifi_runtime.py
are the real ones.
"""
import os
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mp import SI_STARTUP

ROOT = Path(__file__).resolve().parents[2]
SI_DIR = ROOT / 'deploy/smartphone_integrator'
JARS = 'app/eso/hmi/lsd/jars/'
HOOKS = 'app/root/hooks/'
WIFI = 'app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so'
TRAIN = 'MHI2Q_ER_AUG22_P5152'

DIO = '''        "nmea":"0x0003",
        ## 0x5000/* StartNowPlayingUpdates */
        "MessagesSentByAccessory":["0x5000", "0x5002", "0x4C05"],
        "MessagesReceivedFromDevice":["0x4E09", "0x5001", "0x4C04"],
'''
SI_JSON = '''{
    "usb": {
        "galUnsupportedProductIDs":[]
    },
    "children": {
        "gal": {
            "exec": "gal"
        },
        "carplay": {
            "exec": "dio_manager"
        }
    }
}
'''
BOOT = '''#!/bin/sh
/etc/boot/setup.sh
/etc/startup.sh &
echo boot done
'''
PF = b"""pass in quick on lo0
# WLAN to WLAN traffic
block in quick on $wlan_if from any to ($wlan_if)
"""


def elf(name):
    return b'\x7fELF' + ('stock ' + name + ' ').encode() * 40


def stock_files():
    """{path below /mnt: (mode, content)} of a unit that never had the mod."""
    files = {
        JARS + 'stock.jar': b'stock jar ' * 40,
        'app/eso/bin/apps/smartphone_integrator': elf('smartphone_integrator'),
        'app/eso/bin/apps/btstack': elf('btstack'),
        'app/eso/lib/libairplay.so': elf('libairplay'),
        'app/armle/lib/dll/deva-ctrl-qc.so': elf('deva'),
        WIFI: elf('wifi'),
        'system/etc/acdb/mmx2_8064/Speaker_cal.acdb': elf('acdb'),
        'system/etc/eso/production/smartphone_integrator.json': SI_JSON.encode(),
        'system/etc/eso/production/dio_manager.json': DIO.encode(),
        'system/etc/boot/boot.sh': BOOT.encode(),
    }
    for name in ('pf.conf', 'pf.ecm0.conf', 'pf.mlan0.conf', 'pf.ppp0.conf'):
        files['system/etc/' + name] = PF
    executable = re.compile(r'\.sh$|\.so$|/bin/|/sbin/')
    state = {p: (0o755 if executable.search(p) else 0o644, data) for p, data in files.items()}
    state['app/root'] = None
    return state


def payload_files(version):
    """{path below /mnt: (name on the card, content)} of a release."""
    blob = lambda name: ('payload %s %s ' % (version, name)).encode() * 40
    files = {HOOKS + n: (n, blob(n)) for n in (
        'libcarplay_hook.so', 'maneuver_render', 'flag_atlas.rgba', 'carplay_monitor.sh', 'carplay_processes.sh',
        'carplay_cleanup.sh', 'libaa_cluster_hook.so', 'aa_startup.sh', 'libcarplay_apac.so', 'scene_masknet_c.bin')}
    startup = (SI_DIR / 'carplay_startup.sh').read_bytes() + ('# %s\n' % version).encode()
    files[HOOKS + 'carplay_startup.sh'] = ('carplay_startup.sh', startup)
    files[HOOKS + 'carplay.version'] = ('VERSION', version.encode() + b'\n')
    files[JARS + 'carplay_hook.jar'] = ('carplay_hook.jar', blob('carplay_hook.jar'))
    for name in ('carplay_badge_20.png', 'carplay_badge_51.png', 'carplay_dolby_atmos.png'):
        files['app/eso/hmi/lsd/images/' + name] = (name, blob(name))
    files['app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/2199999.png'] = ('2199999.png', blob('2199999.png'))
    return files


def put(path, data, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    path.chmod(mode)


class Unit:
    """One unit tree in `base`, with the install and uninstall cards rewritten to act on it."""

    def __init__(self, base, shell):
        self.base = Path(base)
        self.shell = shell
        self.mnt = self.base / 'mnt'
        self.bin = self.base / 'bin'
        self.rules = self.base / 'rules'
        self.env = {
            'PATH': os.environ.get('PATH', ''), 'CARPLAY_SAVE_WAIT': '0',
            'CARPLAY_MICROPYTHON': str(self.bin / 'micropython'), 'CARPLAY_RUN_DIR': str(self.base / 'ramdisk'),
            'E2P_TRAIN_READ': 'cat %s/e2p' % self.base,
            'E2P_CAR_READ': 'echo 0x000000f1 11 94 53', 'E2P_AMP_READ': 'echo 0x000000fc 02',
        }
        train = TRAIN.encode()
        put(self.base / 'e2p', b'0x000003a0 ' + train.hex(' ').encode() + b'\n')
        for name in ('mount', 'slay'):
            put(self.bin / name, b'#!/bin/sh\nexit 0\n', 0o755)
        # /tmp is /dev/shmem on the unit, where mkdir and rename fail; there is no rmdir
        put(self.rules / 'mkdir', ('#!/bin/sh\nfor a; do case $a in "%s"/tmp/*) echo "mkdir: $a: Function not implemented" >&2; '
                                   'exit 1;; esac; done\nexec /bin/mkdir "$@"\n' % self.base).encode(), 0o755)
        put(self.rules / 'mv', ('#!/bin/sh\nfor a; do case $a in "%s"/tmp/*) echo "mv: $a: Function not implemented" >&2; '
                                'exit 1;; esac; done\nexec /bin/mv "$@"\n' % self.base).encode(), 0o755)
        put(self.rules / 'rmdir', b'#!/bin/sh\necho "rmdir: not found" >&2\nexit 127\n', 0o755)
        mp = Path(__file__).with_name('mp.py')
        put(self.bin / 'micropython',
            ('#!/bin/sh\nexec "%s" -I -S "%s" "%s" "$@"\n' % (sys.executable, mp, self.base)).encode(), 0o755)

    def shell_text(self, path):
        """A card script with every unit path moved below this tree."""
        text = path.read_text()
        text = text.replace('PATH=/proc/boot:', 'PATH=@UNIT@/bin:@UNIT@/rules:/proc/boot:')
        text = text.replace('WIFI_STACK=/sbin/', 'WIFI_STACK=@UNIT@/sbin/')
        text = text.replace('sleep 1', '/bin/sleep 0.02')   # polls for a finished E2P read
        text = re.sub(r'(?<![\w}])/(mnt|tmp|net|HBpersistence|ramdisk)/', r'@UNIT@\g<0>', text)
        text = text.replace('/bin/sh "', self.shell + ' "')
        return text.replace('@UNIT@', str(self.base)).encode()

    def cards(self, version='new'):
        card = self.base / 'card' / version
        res = card / 'carplay'
        put(card / 'custom.sh', self.shell_text(ROOT / 'mods/install_MoreIncredibleBash/mod/custom.sh'))
        for name, data in payload_files(version).values():
            put(res / name, data)
        put(res / 'audio.mode', b'1\n')
        for name in ('carplay_child.json', 'aa_child.json'):
            put(res / name, (SI_DIR / name).read_bytes())
        for name in ('binpatch.py', 'wifi_runtime.py'):
            put(res / name, (ROOT / 'deploy/binpatch' / name).read_bytes())
        for name in ('wireless_install.py', 'btstack_patcher.py', 'si_wireless_patcher.py'):
            put(res / name, b'simulated by mp.py')
        wireless = res / 'wireless'
        put(wireless / 'manifest.json', b'{}')
        put(wireless / 'si_startup', SI_STARTUP + version.encode(), 0o755)
        put(wireless / 'si/libsi_adapter.so', b'adapter ' + version.encode(), 0o755)
        for name in ('wireless-daemon', 'dio_owner_exec', 'wireless_runtime', 'mdns_probe',
                     'wireless_autoconf', 'carplay_install_prep', 'wireless_si_runtime.sh', 'pf_reload_wireless.sh'):
            put(wireless / 'hooks' / name, ('hook %s %s' % (version, name)).encode(), 0o755)
        put(wireless / 'hooks/rc_local_manage.sh',
            self.shell_text(ROOT / 'wireless/integration/rc_local_manage.sh'), 0o755)

        put(self.base / 'card/uninstall/custom.sh',
            self.shell_text(ROOT / 'mods/uninstall_MoreIncredibleBash/mod/custom.sh'))
        return card

    def normal(self, data):
        return data.replace(str(self.base).encode(), b'@UNIT@')

    def read(self):
        """The persistent part of the unit: {path: (mode, content)}, directories as None."""
        state = {}
        for path in self.mnt.rglob('*'):
            rel = path.relative_to(self.mnt).as_posix()
            state[rel] = None if path.is_dir() else (path.stat().st_mode & 0o777, self.normal(path.read_bytes()))
        return state

    def write(self, state):
        """Boot into `state`: /mnt as given, everything in RAM gone."""
        for name in ('mnt', 'tmp', 'ramdisk'):
            shutil.rmtree(self.base / name, ignore_errors=True)
            (self.base / name).mkdir()
        (self.mnt / 'persist').mkdir()
        for rel in sorted(state):
            if state[rel] is None:
                (self.mnt / rel).mkdir(parents=True, exist_ok=True)
            else:
                mode, data = state[rel]
                put(self.mnt / rel, data.replace(b'@UNIT@', str(self.base).encode()), mode)
