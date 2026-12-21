# udev rule for the POWER-Z KM003C (km003c-rs): uaccess for the seat user (cheetah-shell runs a
# logind session on seat0). It must sort before 73-seat-late.rules, and
# services.udev.extraRules ends up in 99-local.rules, so it ships as a package:
#   services.udev.packages = [ (pkgs.callPackage ../pkgs/km003c-udev { }) ];
{ runCommand }:

runCommand "km003c-udev-rules" { } ''
  install -Dm644 ${./71-powerz-km003c.rules} $out/lib/udev/rules.d/71-powerz-km003c.rules
''
