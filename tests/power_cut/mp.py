"""Stand-in for M.I.B.'s MicroPython in the power-cut test: mp.py <unit base> [-X ...] <script> <args>.

The patchers that need Audi binaries are simulated on the synthetic files of unit.py, with the
exit codes and the write pattern of the real ones. wifi_runtime.py runs for real; only its ELF work
is replaced. While a run is being recorded every file
operation first reports a cut point, and every write reports one with half of the data.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import record

ModuleType = type(sys)   # this program starts thousands of times: import as little as possible

SI_STARTUP = b'\x7fELF si-startup: /mnt/app/root/si-wireless/smartphone_integrator '


class File:
    def __init__(self, base, path):
        self.base, self.path, self.fp = base, path, open(path, 'wb')

    def write(self, data):
        half = len(data) // 2
        self.fp.write(data[:half])
        self.fp.flush()
        record.cut(self.base, 'half write ' + self.path)
        self.fp.write(data[half:])
        return len(data)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.fp.close()


def recording(base):
    """open() and os whose changes report a cut point first."""
    def opener(path, mode='r'):
        return File(base, path) if mode == 'wb' else open(path, mode)

    def before(name):
        def call(*args, **kwargs):
            record.cut(base, ' '.join((name,) + args))
            if name in ('rename', 'mkdir') and args[-1].startswith(base + '/tmp/'):
                raise OSError('%s in /tmp, which is /dev/shmem on the unit: %s' % (name, args[-1]))
            return getattr(os, name)(*args, **kwargs)
        return call

    proxy = ModuleType('os')
    proxy.__dict__.update(os.__dict__)
    for name in ('rename', 'remove', 'unlink', 'mkdir', 'rmdir'):
        setattr(proxy, name, before(name))

    def sync():
        record.sync(base)
    proxy.sync = sync
    return opener, proxy


def main():
    base, args = sys.argv[1], sys.argv[2:]
    if args[0] == '-X':
        args = args[2:]
    script, args = args[0], args[1:]
    opener, proxy = recording(base)

    def read(path):
        with open(path, 'rb') as fp:
            return fp.read()

    def emit(path, data):
        with opener(path, 'wb') as fp:
            fp.write(data)
        return 0

    def patch(source, out, mark):
        data = read(source)
        if mark in data:
            return 3
        return emit(out, data + mark) if b'stock ' in data and b'PATCH ' not in data else 1

    name = os.path.basename(script)
    if name == 'binpatch.py':
        target, source, out = args
        # as the real one: the 8-channel patch takes a stock or a 6-channel driver
        data = read(source)
        if target == 'deva_512' and data.endswith(b'PATCH deva.'):
            return emit(out, data[:-len(b'PATCH deva.')] + b'PATCH deva_512.')
        return patch(source, out, ('PATCH %s.' % target).encode())
    if name == 'btstack_patcher.py':
        if args[0] == 'check':
            return 0
        if args[0] == 'is-patched':
            return 0 if b'PATCH BTGX.' in read(args[1]) else 3
        return patch(args[2], args[3], b'PATCH BTGX.')
    if name == 'si_wireless_patcher.py':
        return 0 if args[0] == 'check' else patch(args[1], args[2], b'PATCH wireless.')
    if name == 'wireless_install.py':
        if args[0] == 'check-airplay' and len(args) == 3:
            emit(args[2], b'airplay profile\n')
        if args[0] == 'is-si-launcher':
            return 0 if b'si-startup:' in read(args[2]) else 3
        return 0

    module = ModuleType(name)
    module.open = opener
    exec(compile(read(script), script, 'exec'), module.__dict__)
    module.os = proxy
    if name == 'wifi_runtime.py':
        module.load_resources = lambda directory: (None, None, None)
        module.resolve_iopkt = lambda stack: ({}, None)
        module.resolve_driver = lambda raw: ({}, None) if b'MWLX' not in raw else (None, 'patched')

        def build(raw, *_):
            data = raw + b'PATCH MWLX.'
            return data, {'sha256': module.sha256_bytes(data), 'code_load_va': '0', 'state_load_va': '0'}
        module.build_patched_driver = build
        return module.main([name] + args)
    raise SystemExit('unexpected script ' + name)


if __name__ == '__main__':
    sys.exit(main())
