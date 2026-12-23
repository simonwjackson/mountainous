#!/usr/bin/env python3
"""Make the files of the tabs9u virtual tablet from a finished boot set.

prepare.py BOOTSET ROOTFS OUTDIR [--disk-gib N] [--key FILE] [--module FILE... --system-map FILE]

The disk is UFS-like: 4096-byte sectors, Samsung's partition names, the root
image in userdata and the given boot set in the four boot partitions. Kernel,
ramdisk, command line and bootconfig come out of the images themselves, in the
way Samsung's bootloader combines them (lib/tabs9u/images.nix makes them).
"""
import argparse, binascii, gzip, os, struct, subprocess, uuid

SECTOR = 4096
MIB = 1 << 20
ap = argparse.ArgumentParser()
ap.add_argument('bootset'); ap.add_argument('rootfs'); ap.add_argument('out')
ap.add_argument('--disk-gib', type=int, default=64)
ap.add_argument('--key', help='SSH host key, as the installer adds it')
ap.add_argument('--module', action='append', default=[],
                help='dummy_hcd.ko, then the host drivers (cdc-acm.ko.zst); boot with rdinit=/vm-init')
ap.add_argument('--system-map', help='System.map of the kernel, needed with --module')
a = ap.parse_args()
os.makedirs(a.out, exist_ok=True)
out = lambda n: os.path.join(a.out, n)
read = lambda n: open(os.path.join(a.bootset, n), 'rb').read()
pages = lambda n: (n + 4095) // 4096 * 4096

# boot.img and init_boot.img: header v4, one 4096-byte header page.
boot = read('boot.img')
assert boot[:8] == b'ANDROID!'
ksize = struct.unpack_from('<I', boot, 8)[0]
import zlib
kernel = zlib.decompressobj(31).decompress(boot[4096:4096 + ksize])
assert kernel[56:60] == b'ARMd'
if a.module:
    # Only the build of the kernel can sign a module, and this kernel forces
    # lockdown. Let lockdown_is_locked_down() return 0; nothing else changes.
    symbols = {f[2]: int(f[0], 16) for f in map(str.split, open(a.system_map))}
    at = symbols['lockdown_is_locked_down'] - symbols['_text']
    kernel = kernel[:at] + struct.pack('<III', 0xd503245f, 0x52800000, 0xd65f03c0) + kernel[at + 12:]
open(out('Image'), 'wb').write(kernel)
init = read('init_boot.img')
assert init[:8] == b'ANDROID!'
rsize = struct.unpack_from('<I', init, 12)[0]
generic = init[4096:4096 + rsize]

# vendor_boot.img header v4.
vb = read('vendor_boot.img')
assert vb[:8] == b'VNDRBOOT'
page = struct.unpack_from('<I', vb, 12)[0]
vrsize = struct.unpack_from('<I', vb, 24)[0]
cmdline = vb[28:28 + 2048].split(b'\0')[0].decode()
hsize, dtbsize = struct.unpack_from('<II', vb, 28 + 2048 + 4 + 16)
tsize, _, _, bcsize = struct.unpack_from('<IIII', vb, 28 + 2048 + 4 + 16 + 4 + 4 + 8)
up = lambda n: (n + page - 1) // page * page
off = up(hsize)
vendor = vb[off:off + vrsize]
off += up(vrsize) + up(dtbsize) + up(tsize)
bootconfig = vb[off:off + bcsize].rstrip(b'\0')
# The bootloader adds the model.
bootconfig += b'androidboot.em.model=SM-X910\n'
bootconfig += b'\0' * (-len(bootconfig) % 4 or 4)
trailer = struct.pack('<II', len(bootconfig), sum(bootconfig) & 0xffffffff) + b'#BOOTCONFIG\n'
def cpio(files):
    data = b''
    for number, (name, mode, content) in enumerate([*files, ('TRAILER!!!', 0, b'')], 0x7000):
        fields = (number, mode, 0, 0, 1, 0, len(content), 0, 0, 0, 0, len(name) + 1, 0)
        data += b'070701' + b''.join(b'%08X' % field for field in fields) + name.encode() + b'\0'
        data += b'\0' * (-len(data) % 4) + content
        data += b'\0' * (-len(data) % 4)
    return data
initrd = generic + vendor
if a.module:
    here = os.path.dirname(os.path.abspath(__file__))
    initrd += b'\0' * (-len(initrd) % 512)
    modules = [subprocess.run(['zstdcat', '-f', m], check=True, capture_output=True).stdout for m in a.module]
    initrd += cpio([('vm', 0o40755, b''),
                    *((f'vm/{n}.ko', 0o100644, m) for n, m in enumerate(modules)),
                    ('vm-init', 0o100755, open(os.path.join(here, 'vm-init'), 'rb').read())])
initrd += b'\0' * (-(len(initrd) + len(bootconfig)) % 4)
open(out('initrd'), 'wb').write(initrd + bootconfig + trailer)
open(out('cmdline'), 'w').write(cmdline)
print('cmdline:', cmdline)

# Samsung's GPT names. Only the ones that this system looks at.
parts = {4: ('efs', 20 * MIB), 20: ('boot', 96 * MIB), 21: ('init_boot', 8 * MIB),
         22: ('vendor_boot', 96 * MIB), 23: ('dtbo', 16 * MIB), 24: ('vbmeta', 131072)}
total = a.disk_gib << 30
disk = open(out('ufs.img'), 'wb+')
disk.truncate(total)
lba, table = 256, {}
for n, (name, size) in parts.items():
    table[n] = (name, lba, lba + size // SECTOR - 1)
    lba = (lba + size // SECTOR + 255) // 256 * 256
last = total // SECTOR - 6
table[34] = ('userdata', lba, last - 1)
entries = bytearray(128 * 128)
for n, (name, first, end) in table.items():
    struct.pack_into('<16s16sQQQ72s', entries, (n - 1) * 128,
                     uuid.UUID('0fc63daf-8483-4772-8e79-3d69d8477de4').bytes_le,
                     uuid.uuid5(uuid.NAMESPACE_DNS, name).bytes_le, first, end, 0,
                     name.encode('utf-16-le'))
crc = binascii.crc32(entries)
def header(me, other, tab):
    h = bytearray(struct.pack('<8sIIIIQQQQ16sQIII', b'EFI PART', 0x10000, 92, 0, 0, me, other, 6, last,
                              uuid.uuid5(uuid.NAMESPACE_DNS, 'tabs9u').bytes_le, tab, 128, 128, crc))
    struct.pack_into('<I', h, 16, binascii.crc32(h))
    return h
end = total // SECTOR - 1
mbr = bytearray(SECTOR); mbr[446:462] = struct.pack('<B3sB3sII', 0, b'\0\2\0', 0xEE, b'\xff' * 3, 1, end)
mbr[510:512] = b'\x55\xaa'
for pos, data in ((0, mbr), (1, header(1, end, 2)), (2, entries), (end, header(end, 1, end - 4)), (end - 4, entries)):
    disk.seek(pos * SECTOR); disk.write(data)
for n in (20, 21, 22, 23):
    disk.seek(table[n][1] * SECTOR); disk.write(read(table[n][0] + '.img'))
vbmeta = bytearray(131072); vbmeta[:4] = b'AVB0'; vbmeta[120:124] = b'\0\0\0\2'
disk.seek(table[24][1] * SECTOR); disk.write(vbmeta)
disk.close()

# The root image, sparse, then the key as the installer leaves it.
offset = table[34][1] * SECTOR
subprocess.run(['cp', '--sparse=always', '--no-preserve=mode', a.rootfs, out('root.work')], check=True)
if a.key:
    subprocess.run(['debugfs', '-w', out('root.work')], check=True, text=True, input=f'''mkdir etc/ssh
cd etc/ssh
write {a.key} ssh_host_ed25519_key
sif ssh_host_ed25519_key mode 0100600
cd /
mkdir lib
mkdir lib/firmware
''')
    subprocess.run(['e2fsck', '-f', '-n', out('root.work')], check=True)
subprocess.run(['dd', 'if=' + out('root.work'), 'of=' + out('ufs.img'), 'bs=1M', 'conv=notrunc,sparse',
                'oflag=seek_bytes', f'seek={offset}', 'status=none'], check=True)
os.unlink(out('root.work'))
print('userdata at byte', offset)
