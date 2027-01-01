# Keep the product gates from Korri nix/devices/tabs6/kernel/default.nix.
img="$out/Image"
[ "$(head -c 2 "$img")" = MZ ] || { echo "Image: no PE MZ header"; exit 1; }
[ "$(dd if="$img" bs=1 skip=56 count=4 status=none)" = "$(printf 'ARM\x64')" ] \
  || { echo "Image: no arm64 magic"; exit 1; }

dtb="$out/dtbs/qcom/sm8150-samsung-gts6lwifi.dtb"
dtc -I dtb -O dts -o /dev/null "$dtb" 2>/dev/null || { echo "dtb: does not decompile"; exit 1; }
want() { [ "$2" = "$3" ] || { echo "dtb: $1 is '$2', want '$3'"; exit 1; }; }
want compatible "$(fdtget "$dtb" / compatible)" "samsung,gts6lwifi qcom,sm8150p qcom,sm8150"
want framebuffer "$(fdtget "$dtb" /framebuffer@9c400000 compatible)" "simple-framebuffer"
want framebuffer.reg "$(fdtget -t x "$dtb" /framebuffer@9c400000 reg)" "0 9c400000 0 fa0000"
want panel "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ mdss_dsi0)/panel@0" compatible)" "samsung,ana38401-amsa05rb06"
want mdss.status "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ mdss)" status)" "okay"
[ -e "$mods/kernel/drivers/gpu/drm/panel/panel-samsung-ana38401.ko" ] \
  || { echo "panel-samsung-ana38401.ko not built"; exit 1; }
want wlan_mem.reg "$(fdtget -t x "$dtb" "$(fdtget "$dtb" /__symbols__ wlan_mem)" reg)" "0 c0000000 0 100000"
[ -d "$mods/kernel" ] || { echo "no modules installed"; exit 1; }
venus="$(fdtget "$dtb" /__symbols__ venus)"
want venus "$(fdtget "$dtb" "$venus" compatible)" "qcom,sm8150-iris"
want venus_mem.reg "$(fdtget -t x "$dtb" "$(fdtget "$dtb" /__symbols__ venus_mem)" reg)" "0 97800000 0 500000"
[ -e "$mods/kernel/drivers/usb/typec/s2mm005.ko" ] \
  || { echo "s2mm005.ko not built"; exit 1; }
[ -e "$mods/kernel/drivers/media/platform/qcom/iris/qcom-iris.ko" ] \
  || { echo "qcom-iris.ko not built"; exit 1; }
want sdhc_2.status "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ sdhc_2)" status)" "okay"
for module in power/supply/sm5705_charger input/misc/regulator-haptic input/touchscreen/wacom_w9021; do
  [ -e "$mods/kernel/drivers/$module.ko" ] || { echo "$module.ko not built"; exit 1; }
done
# Nobody drives uart2 and the crypto engine: a vote of theirs keeps all boot votes.
for path in soc@0/geniqup@ac0000/serial@a90000 soc@0/crypto@1dfa000; do
  want "$path.interconnects" "$(fdtget -d none "$dtb" "/$path" interconnects)" none
done
want s-pen "$(fdtget "$dtb" /soc@0/geniqup@cc0000/i2c@c90000/digitizer@56 compatible)" "wacom,w9021"
want s-pen.votes "$(fdtget "$dtb" /soc@0/geniqup@cc0000/i2c@c90000 interconnect-names)" "qup-core qup-config qup-memory"
want ufs.votes "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ ufs_mem_hc)" interconnect-names)" "ufs-ddr cpu-ufs"
want charger "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ i2c4)/charger@49" compatible)" "siliconmitus,sm5705-charger"
want battery_therm "$(fdtget "$dtb" "$(fdtget "$dtb" /__symbols__ pm8150l_adc)/channel@4d" label)" "battery_therm"
