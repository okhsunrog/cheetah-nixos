# Power profiles: power-profiles-daemon's standard D-Bus API (powerprofilesctl, Phosh's and
# our shell's quick settings) with three profiles, applied by cheetah-power-profile:
#
#   performance  the skin zone (virtual-skin, overlays/thermal-skin-policy.dtso) is off:
#                CPUs and GPU run hotter; nothing throttles them for the case temperature
#   balanced     stock's skin thresholds (39/43/46.5/52 C)
#   power-saver  skin thresholds 3 C lower, mid cores capped at 1.7 GHz, big at 1.8 GHz,
#                the GPU at 572 MHz
#
# Every profile keeps the charging skin zone (virtual-skin-charge), the SoC zones' trips,
# quiet-thermal's 57 C critical and the NTC ADC's 59 C shutdown.
#
# On ARM power-profiles-daemon has no driver of its own (its "placeholder" offers balanced
# and power-saver only); its "fake" driver offers all three and does nothing, which is what
# we want: this service does the work.
{ lib, pkgs, ... }:

let
  apply = pkgs.writeShellScript "cheetah-power-profile-apply" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep ]}
    profile=$1
    base=/run/cheetah-power-profile/skin-trips
    zone=""
    for z in /sys/class/thermal/thermal_zone*; do
      [ "$(cat "$z/type")" = virtual-skin ] && zone=$z
    done
    [ -n "$zone" ] || { echo "no virtual-skin zone" >&2; exit 1; }
    # The DT's (balanced) trip temperatures, saved once per boot
    if [ ! -s "$base" ]; then
      mkdir -p "$(dirname "$base")"
      for t in "$zone"/trip_point_*_temp; do echo "$t $(cat "$t")"; done > "$base"
    fi
    shift_trips() {
      while read -r t v; do echo $(( v + $1 )) > "$t"; done < "$base"
    }
    cap_cpus() {  # $1: mid (policy4) max kHz, $2: big (policy6) max kHz; 0 = no cap
      for p in 4:$1 6:$2; do
        d=/sys/devices/system/cpu/cpufreq/policy''${p%%:*}; f=''${p#*:}
        [ -d "$d" ] || continue
        [ "$f" = 0 ] && f=$(cat "$d/cpuinfo_max_freq")
        echo "$f" > "$d/scaling_max_freq"
      done
    }
    cap_gpu() {
      g=/sys/class/devfreq/28000000.gpu
      [ -d "$g" ] || return 0
      f=$1
      [ "$f" = 0 ] && f=$(tr ' ' '\n' < "$g/available_frequencies" | sort -n | tail -1)
      echo "$f" > "$g/max_freq"
    }
    case "$profile" in
      performance)
        shift_trips 0; echo disabled > "$zone/mode"; cap_cpus 0 0; cap_gpu 0 ;;
      balanced)
        shift_trips 0; echo enabled > "$zone/mode"; cap_cpus 0 0; cap_gpu 0 ;;
      power-saver)
        shift_trips -3000; echo enabled > "$zone/mode"
        cap_cpus 1704000 1803000; cap_gpu 572000000 ;;
      *) echo "unknown profile $profile" >&2; exit 2 ;;
    esac
    echo "power profile: $profile"
  '';

  watcher = pkgs.writeShellScript "cheetah-power-profile" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.glib pkgs.systemd ]}
    dest=org.freedesktop.UPower.PowerProfiles
    obj=/org/freedesktop/UPower/PowerProfiles
    current() {
      busctl --system get-property $dest $obj $dest ActiveProfile | grep -o '"[a-z-]*"' | tr -d '"'
    }
    # The virtual sensors come with their modules: wait for the zone
    for i in $(seq 60); do
      grep -qx virtual-skin /sys/class/thermal/thermal_zone*/type 2>/dev/null && break
      sleep 1
    done
    ${apply} "$(current)"
    gdbus monitor --system --dest $dest --object-path $obj |
      while read -r line; do
        p=$(echo "$line" | grep -o "ActiveProfile': <'[a-z-]*'>" | grep -o "'[a-z-]*'>" | tr -d "'>")
        [ -n "$p" ] && ${apply} "$p"
      done
  '';
in
{
  services.power-profiles-daemon.enable = true;
  systemd.services.power-profiles-daemon.environment.POWER_PROFILE_DAEMON_FAKE_DRIVER = "1";

  systemd.services.cheetah-power-profile = {
    description = "Apply the power profile (performance, balanced, power-saver) to the phone";
    # power-profiles-daemon starts after multi-user.target. Pulling this
    # watcher into that same target makes systemd drop its start job.
    wantedBy = [ "graphical.target" ];
    after = [ "power-profiles-daemon.service" ];
    wants = [ "power-profiles-daemon.service" ];
    serviceConfig = {
      ExecStart = watcher;
      Restart = "always";
      RestartSec = 5;
    };
  };
}
