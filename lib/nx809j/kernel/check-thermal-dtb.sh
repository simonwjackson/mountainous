# Sourced by the kernel's postInstall with dtb set to the built board DTB.
expect_fdt() {
  local type="$1" node="$2" property="$3" expected="$4" actual
  actual=$(fdtget -t "$type" "$dtb" "$node" "$property") && [ "$actual" = "$expected" ] || {
    printf '%s: expected %s = %s, got %s\n' "$node" "$property" "$expected" "$actual" >&2
    exit 1
  }
}

bus=/soc@0/arbiter@c400000/spmi@c426000
adc="$bus/pmic@0/adc@9000"
expect_fdt s "$adc" compatible 'qcom,spmi-adc5-gen4'
expect_fdt s "$adc" status okay
# These are SDAM write addresses. Keep them and their IRQs identical to the
# stock NX809J dtbo_a-26.dts (vadc@9000 under SPMI0 SID 0).
expect_fdt x "$adc" reg '9000 9100'
expect_fdt x "$adc" interrupts '0 90 1 1 0 91 1 1'
expect_fdt s "$adc" interrupt-names 'adc-sdam0 adc-sdam1'
expect_fdt x "$adc" '#thermal-sensor-cells' 1
expect_fdt x "$adc" '#io-channel-cells' 1
phandle=$(fdtget -t x "$dtb" "$adc" phandle)

for channel in 3 44 103 144 145; do
  expect_fdt x "$adc/channel@$channel" reg "$channel"
done
for channel in 44 144 145; do
  expect_fdt x "$adc/channel@$channel" qcom,ratiometric ''
  expect_fdt x "$adc/channel@$channel" qcom,adc-tm ''
  expect_fdt u "$adc/channel@$channel" qcom,hw-settle-time 200
done

expect_fdt x /thermal-zones/skin-msm-thermal thermal-sensors "$phandle 144"
expect_fdt x /thermal-zones/xo-thermal thermal-sensors "$phandle 44"
expect_fdt x /thermal-zones/cam-flash-thermal thermal-sensors "$phandle 145"
expect_fdt x "$bus/pmic@1/temp-alarm@a00" io-channels "$phandle 103"
expect_fdt s "$bus/pmic@1/temp-alarm@a00" io-channel-names thermal

# The heat policy (patch 0012): stock's case-temperature steps, one exact
# cooling state per trip, and the fan by case temperature.
cpu0=$(fdtget -t x "$dtb" /cpus/cpu@0 phandle)
cpu6=$(fdtget -t x "$dtb" /cpus/cpu@10000 phandle)
gpu=$(fdtget -t x "$dtb" /soc@0/gpu@3d00000 phandle)
fan=$(fdtget -t x "$dtb" /pwm-fan phandle)
skin=/thermal-zones/skin-msm-thermal
expect_fdt u $skin polling-delay 1000
expect_fdt u $skin polling-delay-passive 1000
step() {
  expect_fdt u "$skin/trips/$1" temperature "$2"
  expect_fdt u "$skin/trips/$1" hysteresis "$3"
  expect_fdt s "$skin/trips/$1" type "$4"
  expect_fdt x "$skin/cooling-maps/$1" cooling-device "$5"
}
step cpu1 43000 1000 passive "$cpu0 4 4 $cpu6 a a"
step cpu2 45000 2000 passive "$cpu0 9 9 $cpu6 e e"
step cpu3 47000 2000 passive "$cpu0 b b $cpu6 f f"
step cpu4 49000 2000 passive "$cpu0 d d $cpu6 10 10"
step cpu5 51000 2000 passive "$cpu0 10 10 $cpu6 11 11"
step cpu6 53000 2000 passive "$cpu0 12 12 $cpu6 14 14"
step gpu1 40000 2000 passive "$gpu 4 4"
step gpu2 42000 2000 passive "$gpu 6 6"
step gpu3 44000 2000 passive "$gpu 7 7"
step gpu4 48000 2000 passive "$gpu b b"
step fan1 35000 2000 active "$fan 7 7"
step fan2 39000 2000 active "$fan c c"
step fan3 42000 2000 active "$fan 10 10"
step fan4 45000 2000 active "$fan 15 15"
for c in 0-0-0 0-0-1 0-1-0 0-1-1 0-2-0 0-2-1 0-3-0 0-3-1 0-4-0 0-4-1 0-5-0 0-5-1 1-0-0 1-0-1 1-1-0 1-1-1; do
  expect_fdt u "/thermal-zones/cpu-$c-thermal/trips/fan-backstop" temperature 90000
  expect_fdt x "/thermal-zones/cpu-$c-thermal/cooling-maps/fan-backstop" cooling-device "$fan 15 15"
done
# The old per-level fan maps on the prime core and GPU are gone.
for z in cpu-1-0-0-thermal gpuss-0-thermal; do
  if fdtget -l "$dtb" "/thermal-zones/$z/cooling-maps" | grep -q '^map1$'; then
    echo "$z: old fan map still present" >&2
    exit 1
  fi
done
