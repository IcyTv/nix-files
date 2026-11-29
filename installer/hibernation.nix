{
  config,
  lib,
  pkgs,
  ...
}: let
  check = pkgs.writeShellScript "check-btrfs-resume" ''
    set -eu
    actual=$(${pkgs.btrfs-progs}/bin/btrfs inspect-internal map-swapfile -r /swap/swapfile)
    booted=""
    for arg in $(cat /proc/cmdline); do
      case "$arg" in resume_offset=*) booted="''${arg#resume_offset=}" ;; esac
    done
    if [ -z "$booted" ] || [ "$actual" != "$booted" ]; then
      echo 'Refusing hibernation: swapfile offset differs from booted resume configuration. Refresh offset, rebuild and reboot.' >&2
      exit 1
    fi
  '';

  # A process holding a memfd_secret() allocation (secretmem_users > 0 in the
  # kernel) makes hibernation fail system-wide regardless of which app it is.
  # This is a systemd-sleep system-sleep hook (see systemd-sleep(8)): it runs
  # on every "pre"/"post" transition for suspend, hibernate, and
  # suspend-then-hibernate alike, with SYSTEMD_SLEEP_ACTION telling us which.
  #
  #  pre:  find and kill anything holding secretmem so the upcoming hibernate
  #        attempt actually succeeds, instead of silently failing.
  #  post: systemd sets SYSTEMD_SLEEP_ACTION=suspend-after-failed-hibernate
  #        only when a hibernate attempt just failed and it fell back to a
  #        plain suspend (src/sleep/sleep.c) -- which otherwise leaves the
  #        machine suspended with no further monitoring at all. This fires on
  #        a wakeup that already happened for free (the ACPI low-battery
  #        alarm or HibernateDelaySec timer systemd already arms), so it adds
  #        no extra polling drain: either restart monitoring, or if the
  #        battery is critical, force a poweroff (the one action that never
  #        depends on hibernation working).
  hibernateGuard = pkgs.writeShellScript "hibernate-guard" ''
    set -eu
    phase="$1"

    notify_all() {
      msg="$1"
      for bus in /run/user/*/bus; do
        [ -S "$bus" ] || continue
        uid=$(basename "$(dirname "$bus")")
        user=$(${pkgs.coreutils}/bin/id -un "$uid" 2>/dev/null) || continue
        ${pkgs.util-linux}/bin/runuser -u "$user" -- \
          env DBUS_SESSION_BUS_ADDRESS="unix:path=$bus" XDG_RUNTIME_DIR="/run/user/$uid" \
          ${pkgs.libnotify}/bin/notify-send -u critical "Hibernation guard" "$msg" 2>/dev/null || true
      done
    }

    case "$phase" in
      pre)
        pids=$(
          { ${pkgs.ripgrep}/bin/rg -l secretmem /proc/[0-9]*/maps 2>/dev/null \
              | ${pkgs.gnused}/bin/sed -E 's#/proc/([0-9]+)/maps#\1#';
            for fd in /proc/[0-9]*/fd/*; do
              case "$(readlink "$fd" 2>/dev/null)" in
                *secretmem*) echo "$fd" | ${pkgs.coreutils}/bin/cut -d/ -f3 ;;
              esac
            done; } | sort -un
        )
        [ -n "$pids" ] || exit 0

        for pid in $pids; do
          name=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
          [ -n "$name" ] || name=$(cat "/proc/$pid/comm" 2>/dev/null)
          [ -n "$name" ] || continue
          echo "terminating pid $pid ($name): holds a secretmem allocation that blocks hibernation" \
            | ${pkgs.systemd}/bin/systemd-cat -t hibernate-guard -p warning
          notify_all "Closing \"$name\" -- it blocks hibernation by holding protected memory."
          kill -TERM "$pid" 2>/dev/null || true
        done

        sleep 2
        for pid in $pids; do
          kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
        done
        ;;
      post)
        [ "''${SYSTEMD_SLEEP_ACTION:-}" = "suspend-after-failed-hibernate" ] || exit 0

        capacity_file=$(ls /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -1)
        if [ -n "$capacity_file" ]; then
          capacity=$(cat "$capacity_file")
        else
          capacity=100
        fi

        if [ "$capacity" -le 5 ]; then
          echo "battery at ''${capacity}% and hibernation unavailable: forcing poweroff" \
            | ${pkgs.systemd}/bin/systemd-cat -t hibernate-guard -p err
          ${pkgs.systemd}/bin/systemctl --no-block poweroff
        else
          echo "battery at ''${capacity}%: restarting suspend-then-hibernate monitoring after failed hibernate" \
            | ${pkgs.systemd}/bin/systemd-cat -t hibernate-guard -p warning
          ${pkgs.systemd}/bin/systemctl --no-block restart systemd-suspend-then-hibernate.service
        fi
        ;;
    esac
  '';
in {
  # Old boot generations must not hibernate into a recreated/relocated swapfile.
  systemd.services =
    lib.mkIf (config.boot.resumeDevice != "")
    (lib.genAttrs ["systemd-hibernate" "systemd-hybrid-sleep" "systemd-suspend-then-hibernate"]
      (_: {serviceConfig.ExecStartPre = [check];}));

  environment.etc."systemd/system-sleep/hibernate-guard".source = hibernateGuard;
}
