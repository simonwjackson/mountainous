# Plain stage-2 policy from device/rootfs: keep the kernel and initrd intact.
{ ... }:
{
  environment.etc = {
    "systemd/system.conf.d/90-nx809j-watchdog.conf".source = ./denial/tuning/90-nx809j-watchdog.conf;
    "sysctl.d/70-nx809j-hang.conf".source = ./denial/tuning/70-nx809j-hang.conf;
    "tmpfiles.d/nx809j-cpufreq-boost.conf".source = ./denial/tuning/nx809j-cpufreq-boost.conf;
    "modprobe.d/nx809j-iris-vaapi.conf".source = ./denial/tuning/nx809j-iris-vaapi.conf;
  };
}
