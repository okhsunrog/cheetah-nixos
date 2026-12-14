# Exercise both logind settings without changing the configured boot target.
{ pkgs, system, kernel }:
let
  inherit (pkgs) lib;
  variant = mode: (system.extendModules {
    modules = [ { cheetah.sleep.mode = lib.mkForce mode; } ];
  }).config;
  deep = variant "deep";
  idle = variant "s2idle";
  settings = cfg: cfg.systemd.sleep.settings.Sleep;
  required = cfg: cfg.systemd.services."systemd-suspend".unitConfig.AssertPathExists or null;
  radioRules = cfg: lib.filter
    (line: lib.hasInfix ''DRIVERS=="brcmfmac"'' line && lib.hasInfix "0x4441" line)
    (lib.splitString "\n" cfg.services.udev.extraRules);
in {
  cheetah-sleep =
    assert !system.config.cheetah.sleep.automatic;
    assert !(system.config.systemd.services ? cheetah-auto-sleep);
    assert system.config.services.logind.settings.Login.IdleAction == "ignore";
    assert system.config.services.logind.settings.Login.HandlePowerKey == "ignore";
    assert (settings idle).SuspendState == "freeze";
    assert !(settings idle ? MemorySleepMode);
    assert required idle == null;
    assert radioRules idle == [ ];
    assert (settings deep).SuspendState == "mem";
    assert (settings deep).MemorySleepMode == "deep";
    assert required deep == "/sys/devices/gs201-sleep";
    assert lib.length (radioRules deep) == 1;
    assert lib.hasInfix ''ATTR{device/power/wakeup}="disabled"'' (lib.head (radioRules deep));
    pkgs.runCommand "cheetah-sleep-policy-check" {
      nativeBuildInputs = [ pkgs.jq ];
    } ''
      cp ${./guard.sh} guard.sh
      # test.sh also generates executable mocks with this interpreter.
      substitute ${./test.sh} test.sh --replace-fail '#!/usr/bin/env bash' '#!${pkgs.runtimeShell}'
      bash test.sh
      touch "$out"
    '';

  # A full kernel update replaces the updates/ tree. Check that the release
  # retained the drivers that were previously provided only by that tree.
  cheetah-sleep-kernel = pkgs.runCommand "cheetah-sleep-kernel-check" { } ''
    grep -Fxq 'CONFIG_GS201_SLEEP=y' ${kernel.configfile}
    grep -wq gs201_syscore_suspend ${kernel.out}/System.map
    cd ${kernel.modules}/lib/modules/${kernel.modDirVersion}/kernel
    for name in aoc_core phy-gs201-pcie tcpm gs-decon panel-samsung-s6e3hc4 \
                max77759_charger pca9468_charger s5p-mfc thermal-virtual \
                gs-dsim-cmd gs201-mif-devfreq pcie-gs201 brcmfmac; do
      file=$(find . -type f \( -name "$name.ko" -o -name "$name.ko.xz" -o -name "$name.ko.zst" \) -print -quit)
      if [ ! -s "$file" ]; then
        echo "Missing Cheetah kernel module $name" >&2
        exit 1
      fi
      echo "$file" >>"$out"
    done
  '';
}
