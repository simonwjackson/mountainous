#!/usr/bin/env python3
"""Make the files of the virtual tablet (run.sh) from a finished boot set.

prepare.py boot BOOTSET|DISK OUT [--module FILE... --system-map FILE]
  Image, initrd and cmdline, out of the images themselves, in the way Samsung's
  bootloader combines them. DISK is a ufs.img: then the images are the ones in
  its boot partitions.
prepare.py disk BOOTSET OUT --gib N [--root FILE] [--key FILE]
  ufs.img: 4096-byte sectors, Samsung's partition names, BOOTSET in the four
  boot partitions, and the root image in userdata. With --key it gets the SSH
  host key and the model, as the installer leaves it. Without --root userdata is
  empty.
"""
import argparse, binascii, os, struct, subprocess, uuid, zlib

SECTOR = 4096
MIB = 1 << 20
# number: (Samsung's GPT name, size). Only the ones that this system looks at.
PARTS = {4: ('efs', 20 * MIB), 20: ('boot', 96 * MIB), 21: ('init_boot', 8 * MIB),
         22: ('vendor_boot', 96 * MIB), 23: ('dtbo', 16 * MIB), 24: ('vbmeta', 131072)}


def layout(sectors):
    lba, table = 256, {}
    for n, (name, size) in PARTS.items():
        table[n] = (name, lba, lba + size // SECTOR - 1)
        lba = (lba + size // SECTOR + 255) // 256 * 256
    table[34] = ('userdata', lba, sectors - 7)
    return table


def read_part(source, number):
    name = PARTS[number][0]
    if os.path.isdir(source):
        return open(f'{source}/{name}.img', 'rb').read()
    first = layout(os.path.getsize(source) // SECTOR)[number][1]
    with open(source, 'rb') as disk:
        disk.seek(first * SECTOR)
        return disk.read(PARTS[number][1])


def cpio(files):
    data = b''
    for number, (name, mode, content) in enumerate([*files, ('TRAILER!!!', 0, b'')], 0x7000):
        fields = (number, mode, 0, 0, 1, 0, len(content), 0, 0, 0, 0, len(name) + 1, 0)
        data += b'070701' + b''.join(b'%08X' % field for field in fields) + name.encode() + b'\0'
        data += b'\0' * (-len(data) % 4) + content
        data += b'\0' * (-len(data) % 4)
    return data


def boot(a):
    # boot and init_boot: header v4, one 4096-byte header page.
    image = read_part(a.bootset, 20)
    assert image[:8] == b'ANDROID!'
    kernel = zlib.decompressobj(31).decompress(image[4096:4096 + struct.unpack_from('<I', image, 8)[0]])
    assert kernel[56:60] == b'ARMd'
    if a.module:
        # Only the build of the kernel can sign a module, and this kernel forces
        # lockdown. Let lockdown_is_locked_down() return 0; nothing else changes.
        # linux-perpetua has no lockdown and takes any module.
        symbols = {f[2]: int(f[0], 16) for f in map(str.split, open(a.system_map))}
        if 'lockdown_is_locked_down' in symbols:
            at = symbols['lockdown_is_locked_down'] - symbols['_text']
            kernel = kernel[:at] + struct.pack('<III', 0xd503245f, 0x52800000, 0xd65f03c0) + kernel[at + 12:]
    image = read_part(a.bootset, 21)
    assert image[:8] == b'ANDROID!'
    initrd = image[4096:4096 + struct.unpack_from('<I', image, 12)[0]]
    image = read_part(a.bootset, 22)
    assert image[:8] == b'VNDRBOOT'
    page = struct.unpack_from('<I', image, 12)[0]
    ramdisk_size = struct.unpack_from('<I', image, 24)[0]
    cmdline = image[28:28 + 2048].split(b'\0')[0].decode()
    header_size, dtb_size = struct.unpack_from('<II', image, 2096)
    table_size, _, _, config_size = struct.unpack_from('<IIII', image, 2112)
    up = lambda n: (n + page - 1) // page * page
    at = up(header_size)
    initrd += image[at:at + ramdisk_size]
    at += up(ramdisk_size) + up(dtb_size) + up(table_size)
    # The bootloader adds the model, and a key that is there already. So the kernel
    # drops all of it, here as on the tablet: "Value is redefined".
    config = image[at:at + config_size].rstrip(b'\0') + b'androidboot.hardware=qcom\nandroidboot.em.model=SM-X910\n'
    config += b'\0' * (-len(config) % 4 or 4)
    if a.module:
        here = os.path.dirname(os.path.abspath(__file__))
        modules = [subprocess.run(['zstdcat', '-f', m], check=True, capture_output=True).stdout for m in a.module]
        initrd += b'\0' * (-len(initrd) % 512)
        initrd += cpio([('vm', 0o40755, b''),
                        *((f'vm/{n}.ko', 0o100644, m) for n, m in enumerate(modules)),
                        ('vm-init', 0o100755, open(f'{here}/vm-init', 'rb').read())])
    initrd += b'\0' * (-(len(initrd) + len(config)) % 4) + config
    initrd += struct.pack('<II', len(config), sum(config) & 0xffffffff) + b'#BOOTCONFIG\n'
    for name, data in (('Image', kernel), ('initrd', initrd), ('cmdline', cmdline.encode())):
        open(f'{a.out}/{name}', 'wb').write(data)
    print('cmdline:', cmdline)


def disk(a):
    sectors = (a.gib << 30) // SECTOR
    table, last = layout(sectors), sectors - 6
    entries = bytearray(128 * 128)
    for n, (name, first, end) in table.items():
        struct.pack_into('<16s16sQQQ72s', entries, (n - 1) * 128,
                         uuid.UUID('0fc63daf-8483-4772-8e79-3d69d8477de4').bytes_le,
                         uuid.uuid5(uuid.NAMESPACE_DNS, name).bytes_le, first, end, 0, name.encode('utf-16-le'))

    def header(me, other, at):
        h = bytearray(struct.pack('<8sIIIIQQQQ16sQIII', b'EFI PART', 0x10000, 92, 0, 0, me, other, 6, last,
                                  uuid.uuid5(uuid.NAMESPACE_DNS, 'tabs9u').bytes_le, at, 128, 128,
                                  binascii.crc32(entries)))
        struct.pack_into('<I', h, 16, binascii.crc32(h))
        return h

    end = sectors - 1
    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack('<B3sB3sII', 0, b'\0\2\0', 0xEE, b'\xff' * 3, 1, min(end, 0xffffffff))
    mbr[510:512] = b'\x55\xaa'
    vbmeta = bytearray(131072)
    vbmeta[:4], vbmeta[120:124] = b'AVB0', b'\0\0\0\2'
    path = f'{a.out}/ufs.img'
    with open(path, 'wb') as f:
        f.truncate(sectors * SECTOR)
        writes = [(0, mbr), (1, header(1, end, 2)), (2, entries), (end - 4, entries), (end, header(end, 1, end - 4)),
                  (table[24][1], vbmeta)]
        writes += [(table[n][1], read_part(a.bootset, n)) for n in (20, 21, 22, 23)]
        for at, data in writes:
            f.seek(at * SECTOR)
            f.write(data)
    if not a.root:
        return
    root = f'{a.out}/root.work'
    subprocess.run(['cp', '--sparse=always', '--no-preserve=mode', a.root, root], check=True)
    if a.key:
        model = f'{a.out}/model.work'
        open(model, 'w').write('SM-X910\n')
        subprocess.run(['debugfs', '-w', root], check=True, text=True, input=f'''mkdir etc/ssh
cd etc/ssh
write {a.key} ssh_host_ed25519_key
sif ssh_host_ed25519_key mode 0100600
cd /
mkdir lib
mkdir lib/firmware
mkdir var
mkdir var/lib
mkdir var/lib/tabs9u
cd var/lib/tabs9u
write {model} model
''')
        os.unlink(model)
        subprocess.run(['e2fsck', '-f', '-n', root], check=True)
    subprocess.run(['dd', f'if={root}', f'of={path}', 'bs=1M', 'conv=notrunc,sparse', 'oflag=seek_bytes',
                    f'seek={table[34][1] * SECTOR}', 'status=none'], check=True)
    os.unlink(root)


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = ap.add_subparsers(required=True)
p = sub.add_parser('boot')
p.set_defaults(run=boot)
p.add_argument('bootset')
p.add_argument('out')
p.add_argument('--module', action='append', default=[],
               help='dummy_hcd.ko, then the host drivers (cdc-acm.ko.zst); boot with rdinit=/vm-init')
p.add_argument('--system-map', help='System.map of the kernel, needed with --module')
p = sub.add_parser('disk')
p.set_defaults(run=disk)
p.add_argument('bootset')
p.add_argument('out')
p.add_argument('--gib', type=int, required=True)
p.add_argument('--root')
p.add_argument('--key')
a = ap.parse_args()
os.makedirs(a.out, exist_ok=True)
a.run(a)
