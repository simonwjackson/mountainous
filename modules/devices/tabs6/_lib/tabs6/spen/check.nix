# The driver's pen charging and power against a simulated digitizer.
{ pkgs, source }:
pkgs.runCommandCC "tabs6-spen" { nativeBuildInputs = [ pkgs.gitMinimal ]; } ''
  mkdir -p drivers/input/touchscreen
  cp ${source}/drivers/input/touchscreen/wacom_w9021.c drivers/input/touchscreen/
  chmod -R u+w drivers
  git apply --include='drivers/*' ${../s-pen.patch}
  git apply ${./w9021.patch}
  sed -e '/^#include/d' -e '/^static int w9021_probe/,$d' drivers/input/touchscreen/wacom_w9021.c > driver.c
  cp ${./charge.test.c} charge.test.c
  $CC -std=gnu11 -Wall -Wno-unused -Wno-unused-value -fsanitize=undefined,address -I. charge.test.c -o t
  ./t | tee $out
''
