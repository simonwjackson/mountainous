#!/usr/bin/env python3
"""Change QEMU's virt device tree into a stand-in for the tablet.

devicetree.py < virt.dts > tablet.dts

- The first virtio-mmio slot (the disk) sits below 1d84000.ufshc, so the
  guards of lib/tabs9u/boot-set.sh see the sysfs path of the tablet's UFS.
- Samsung's sec_log ring exists, so the kernel's persistent console writes the
  text that TWRP later shows as /proc/last_kmsg. QMP pmemsave reads it.
The root compatible stays QEMU's: the port's private calls depend on it.
"""
import re, sys
s = sys.stdin.read()
m = re.search(r'\n\tvirtio_mmio@a000000 \{.*?\n\t\};\n', s, re.S)
s = s.replace(m.group(0), '\n\tufshc@1d84000 {\n\t\tcompatible = "simple-bus";\n\t\treg = <0x00 0x1d84000 0x00 0x3000>;\n'
              '\t\t#address-cells = <0x02>;\n\t\t#size-cells = <0x02>;\n\t\tranges;\n' + m.group(0) + '\t};\n')
s = s.replace('\n\tpsci {', '''
	reserved-memory {
		#address-cells = <0x02>;
		#size-cells = <0x02>;
		ranges;
		sec_log: sec-log@80200000 { reg = <0x00 0x80200000 0x00 0x200000>; };
	};
	sec-kernel-log {
		compatible = "samsung,gts9uwifi-sec-kernel-log";
		memory-region = <&sec_log>;
	};

	psci {''', 1)
print(s)
