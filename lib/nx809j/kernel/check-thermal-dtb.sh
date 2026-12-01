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
