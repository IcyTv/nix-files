{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.icy.hibernation;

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

  # This is a systemd-sleep system-sleep hook (see systemd-sleep(8)): it runs
  # on every "pre"/"post" transition for suspend, hibernate, and
  # suspend-then-hibernate alike, with SYSTEMD_SLEEP_ACTION telling us which
  # phase is about to happen ("suspend", "hibernate", or
  # "suspend-after-failed-hibernate").
  #
  # user.slice is FROZEN while this runs: user processes can't handle SIGTERM
  # (only SIGKILL takes effect) and the user's notification daemon can't
  # answer, so notifications are queued in $pending and sent from "post".
  #
  #  pre, every action:
  #        A process holding a memfd_secret() allocation (secretmem_users > 0)
  #        makes hibernation fail system-wide; kill it.
  #  pre, before an actual hibernation (incl. the hibernate phase of
  #        suspend-then-hibernate):
  #        The image is written to swap. If used RAM won't fit in free swap
  #        the kernel fails with ENOMEM/ENOSPC -- and on this amdgpu the
  #        failed attempt's device thaw can wedge the GPU (and logind with
  #        it), leaving the laptop awake and draining. So make room first by
  #        killing disposable processes, largest first, only until it fits:
  #          1. names in icy.hibernation.disposableProcesses (language
  #             servers etc. -- editors restart them on demand);
  #          2. user processes that marked themselves more OOM-killable than
  #             their session default (browser renderers, ...).
  #  post: deliver queued notifications. If systemd fell back to plain
  #        suspend after a failed hibernate (suspend-after-failed-hibernate),
  #        either restart suspend-then-hibernate monitoring, or, if the
  #        battery is critical, force a poweroff (the one action that never
  #        depends on hibernation working).
  hibernateGuard = pkgs.writeShellScript "hibernate-guard" ''
    set -eu
    export PATH=${lib.makeBinPath (with pkgs; [coreutils gawk gnused procps util-linux systemd ripgrep libnotify])}
    phase="$1"
    action="''${SYSTEMD_SLEEP_ACTION:-$2}"
    pending=/run/hibernate-guard/pending
    disposable=(${lib.escapeShellArgs cfg.disposableProcesses})

    log() { echo "$2" | systemd-cat -t hibernate-guard -p "$1"; }
    queue_notify() { mkdir -p "''${pending%/*}"; echo "$1" >> "$pending"; }

    notify_all() {
      msg="$1"
      for bus in /run/user/*/bus; do
        [ -S "$bus" ] || continue
        uid=$(basename "$(dirname "$bus")")
        user=$(id -un "$uid" 2>/dev/null) || continue
        runuser -u "$user" -- \
          env DBUS_SESSION_BUS_ADDRESS="unix:path=$bus" XDG_RUNTIME_DIR="/run/user/$uid" \
          notify-send -u critical "Hibernation guard" "$msg" 2>/dev/null || true
      done
    }

    proc_name() {
      local name
      name=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null) || true
      [ -n "$name" ] || name=$(cat "/proc/$1/comm" 2>/dev/null) || true
      echo "''${name:0:80}"
    }

    kill_and_wait() {
      kill -KILL "$1" 2>/dev/null || return 0
      for _ in $(seq 50); do
        [ -e "/proc/$1" ] || return 0
        sleep 0.1
      done
    }

    meminfo() { awk -v k="$1:" '$1 == k { print $2 }' /proc/meminfo; }
    # To snapshot, the kernel first swaps out until the image fits in half of
    # RAM, then writes the (at most half-RAM) image to swap: either way every
    # used page ends up in swap. Use that (uncompressed) plus 10% margin.
    swap_needed() { echo $(( ($(meminfo MemTotal) - $(meminfo MemAvailable)) * 11 / 10 )); }
    fits() { [ "$(meminfo SwapFree)" -ge "$(swap_needed)" ]; }
    size_kb() { awk '/^(VmRSS|VmSwap):/ { s += $2 } END { print s + 0 }' "/proc/$1/status" 2>/dev/null || echo 0; }

    # "<size_kb> <pid>" for processes whose exe or comm is in the list.
    list_named() {
      local d pid exe comm pat
      for d in /proc/[0-9]*; do
        pid=''${d#/proc/}
        exe=$(readlink "$d/exe" 2>/dev/null) || continue
        exe=$(basename "$exe"); exe=''${exe#.}; exe=''${exe%-wrapped}
        comm=$(cat "$d/comm" 2>/dev/null) || continue
        for pat in "''${disposable[@]}"; do
          if [ "$exe" = "$pat" ] || [ "$comm" = "$pat" ]; then
            echo "$(size_kb "$pid") $pid"
            break
          fi
        done
      done | sort -rn
    }

    # "<size_kb> <pid>" for user processes whose oom_score_adj is above their
    # session's default (i.e. they opted into being killed first, like
    # browser renderers). The default is the most common value among that
    # user's processes (DefaultOOMScoreAdjust of the user manager, usually
    # 200), so nothing is hardcoded.
    list_flagged() {
      local d pid uid adj
      for d in /proc/[0-9]*; do
        pid=''${d#/proc/}
        uid=$(awk '/^Uid:/ { print $2 }' "$d/status" 2>/dev/null) || continue
        [ -n "$uid" ] && [ "$uid" -ge 1000 ] || continue
        adj=$(cat "$d/oom_score_adj" 2>/dev/null) || continue
        echo "$uid $adj $(size_kb "$pid") $pid"
      done | awk '
        { n[$1 " " $2]++; line[NR] = $0 }
        END {
          for (k in n) { split(k, f, " "); if (n[k] > best[f[1]]) { best[f[1]] = n[k]; base[f[1]] = f[2] } }
          for (i = 1; i <= NR; i++) { split(line[i], f, " "); if (f[2] > base[f[1]]) print f[3], f[4] }
        }' | sort -rn
    }

    make_room() {
      fits && return 0
      log warning "need $(( $(swap_needed) / 1024 )) MiB swap for the image, $(( $(meminfo SwapFree) / 1024 )) MiB free: killing disposable processes"
      local lister size pid name freed=0
      for lister in list_named list_flagged; do
        while read -r size pid; do
          fits && break 2
          name=$(proc_name "$pid")
          log warning "killing pid $pid ($name, $(( size / 1024 )) MiB) to make room for hibernation"
          kill_and_wait "$pid"
          freed=$(( freed + size ))
        done < <($lister)
      done
      if [ "$freed" -gt 0 ]; then
        queue_notify "Killed processes using $(( freed / 1024 )) MiB to make room for hibernation (see journalctl -t hibernate-guard)."
      fi
      if ! fits; then
        log err "still short: need $(( $(swap_needed) / 1024 )) MiB swap, $(( $(meminfo SwapFree) / 1024 )) MiB free; hibernation will likely fail"
        queue_notify "Hibernation was likely to fail: not enough free swap even after killing disposable processes."
      fi
    }

    kill_secretmem() {
      local pids pid name
      pids=$(
        { rg -l secretmem /proc/[0-9]*/maps 2>/dev/null \
            | sed -E 's#/proc/([0-9]+)/maps#\1#';
          for fd in /proc/[0-9]*/fd/*; do
            case "$(readlink "$fd" 2>/dev/null)" in
              *secretmem*) echo "$fd" | cut -d/ -f3 ;;
            esac
          done; } | sort -un
      ) || true
      [ -n "$pids" ] || return 0

      for pid in $pids; do
        name=$(proc_name "$pid")
        [ -n "$name" ] || continue
        log warning "terminating pid $pid ($name): holds a secretmem allocation that blocks hibernation"
        queue_notify "Closed \"$name\" -- it blocked hibernation by holding protected memory."
        kill -TERM "$pid" 2>/dev/null || true
      done

      sleep 2
      for pid in $pids; do
        kill_and_wait "$pid"
      done
    }

    case "$phase" in
      pre)
        kill_secretmem
        case "$action" in
          hibernate | hybrid-sleep) make_room ;;
        esac
        ;;
      post)
        if [ -s "$pending" ]; then
          while IFS= read -r msg; do notify_all "$msg"; done < "$pending"
          rm -f "$pending"
        fi

        [ "$action" = "suspend-after-failed-hibernate" ] || exit 0

        capacity_file=$(ls /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -1) || true
        if [ -n "$capacity_file" ]; then
          capacity=$(cat "$capacity_file")
        else
          capacity=100
        fi

        if [ "$capacity" -le 5 ]; then
          log err "battery at ''${capacity}% and hibernation unavailable: forcing poweroff"
          systemctl --no-block poweroff
        else
          log warning "battery at ''${capacity}%: restarting suspend-then-hibernate monitoring after failed hibernate"
          systemctl --no-block restart systemd-suspend-then-hibernate.service
        fi
        ;;
    esac
  '';
in {
  options.icy.hibernation.disposableProcesses = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [
      "rust-analyzer"
      "clangd"
      "nixd"
      "nil"
      "gopls"
      "lua-language-server"
      "zls"
      "marksman"
      "taplo"
    ];
    description = ''
      Executable (or comm) names that may be SIGKILLed right before
      hibernating when free swap can't hold the image, largest first. Meant
      for processes that are restarted on demand, like language servers.
      Processes that raised their own oom_score_adj above their session's
      default are also eligible, without being listed here.
    '';
  };

  config = {
    # Old boot generations must not hibernate into a recreated/relocated swapfile.
    systemd.services =
      lib.mkIf (config.boot.resumeDevice != "")
      (lib.genAttrs ["systemd-hibernate" "systemd-hybrid-sleep" "systemd-suspend-then-hibernate"]
        (_: {serviceConfig.ExecStartPre = [check];}));

    environment.etc."systemd/system-sleep/hibernate-guard".source = hibernateGuard;
  };
}
