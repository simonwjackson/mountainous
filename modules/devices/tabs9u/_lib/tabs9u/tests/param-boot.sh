# param-boot.sh against a file. It may change byte 0 only, and only 00 <-> 02.
set -euo pipefail
head -c 65536 /dev/urandom > param.rest
fresh() { { printf "$1"; cat param.rest; } > param; }
rest() { tail -c +2 param | cmp - param.rest; }
run() { TABS9U_TEST_PARAM=$PWD/param bash "$PARAM_BOOT" "$@"; }
is() { [ "$(head -c 1 param | od -An -tx1 | tr -d ' ')" = "$1" ] || { echo "FAIL: byte is not $1"; exit 1; }; }
fresh '\x00'; [ "$(run show)" = 00 ]; is 00
[ "$(run recovery)" = 02 ]; is 02; rest
[ "$(run recovery)" = 02 ]; is 02; rest
[ "$(run normal)" = 00 ]; is 00; rest
for byte in 01 03 ff; do
  fresh "\\x$byte"
  for word in show recovery normal; do if run $word 2>/dev/null; then echo "FAIL: took $byte"; exit 1; fi; done
  is $byte; rest
done
fresh '\x00'; if run 2>/dev/null; then echo "FAIL: no word"; exit 1; fi; is 00
if run off 2>/dev/null; then echo "FAIL: a wrong word"; exit 1; fi; is 00; rest
echo "param-boot: all cases passed"
