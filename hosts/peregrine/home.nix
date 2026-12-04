{
  config,
  lib,
  pkgs,
  inputs,
  osConfig,
  ...
}: let
  m = builtins.fromJSON (builtins.readFile ./install.json);

  # thinkpad_acpi's platform::mute/platform::micmute LEDs are hardwired by the
  # kernel's snd_ctl_led to this laptop's ALC257 codec (card "Generic_1") -
  # Master Playback Switch and Capture Switch - regardless of which device
  # PipeWire actually has as the default sink/source. Mirror the real default
  # device's mute state onto those two dummy switches so the LEDs track
  # Bluetooth/HDMI/etc outputs and the ACP PDM array mic (which exposes no
  # hardware mute switch of its own) instead of only the unused analog jacks.
  muteLedSync = pkgs.writeShellApplication {
    name = "mute-led-sync";
    runtimeInputs = [pkgs.pipewire pkgs.jq pkgs.alsa-utils];
    text = ''
      # shellcheck disable=SC2016
      filter='
        . as $root
        | ($root[] | select(.props."metadata.name"? == "default") | .metadata) as $md
        | (($md[] | select(.key=="default.audio.sink") | .value.name) // "") as $sinkname
        | (($md[] | select(.key=="default.audio.source") | .value.name) // "") as $srcname
        | (((first($root[] | select(.info.props."node.name"? == $sinkname)) // {})
            | (.info.params.Props // [] | map(select(has("mute"))) | (.[0].mute // false)))) as $sinkmute
        | (((first($root[] | select(.info.props."node.name"? == $srcname)) // {})
            | (.info.params.Props // [] | map(select(has("mute"))) | (.[0].mute // false)))) as $srcmute
        | "\($sinkmute) \($srcmute)"
      '

      last=""
      update_leds() {
        local sink_mute src_mute
        read -r sink_mute src_mute < <(pw-dump | jq -r "$filter")
        [ "$sink_mute $src_mute" = "$last" ] && return 0
        last="$sink_mute $src_mute"
        amixer -c Generic_1 cset iface=MIXER,name='Master Playback Switch' \
          "$([ "$sink_mute" = true ] && echo off || echo on)" >/dev/null
        amixer -c Generic_1 cset iface=MIXER,name='Capture Switch' \
          "$([ "$src_mute" = true ] && echo off || echo on)" >/dev/null
      }

      update_leds
      # Only wake on Node/Device/Metadata changes. Every pw-dump/wpctl call
      # registers (and drops) a PipeWire Client object; reacting to those made
      # this loop (and btd700-guard's) retrigger each other ~150x/s.
      pw-dump --monitor \
        | jq --unbuffered -c 'select(any(.[]; .type? | IN("PipeWire:Interface:Node", "PipeWire:Interface:Device", "PipeWire:Interface:Metadata"))) | 1' \
        | while IFS= read -r _; do update_leds; done
    '';
  };

  # The BTD 700's ALSA card drops out of its full "stereo output + mono
  # mic" profile to the stereo-output-only one (or comes back muted) on
  # boot/replug/profile churn, which silently kills playback despite
  # PipeWire showing an active stream. Force it back every time anything
  # changes rather than relying on WirePlumber's saved-state restore,
  # which isn't winning that race.
  btd700Guard = pkgs.writeShellApplication {
    name = "btd700-guard";
    runtimeInputs = [pkgs.pipewire pkgs.wireplumber pkgs.jq];
    text = ''
      # shellcheck disable=SC2016
      filter='
        (first(.[] | select(.info.props."device.name"? == "alsa_card.usb-Sennheiser_BTD_700_09B88CA9F6AC9AAB3C08-02")) // {}) as $card
        | ($card.id // "") as $cardid
        | (($card.info.params.Profile // [])[0].name // "") as $activeprofile
        | ((($card.info.params.EnumProfile // []) | map(select(.name=="output:analog-stereo")) | (.[0].index // -1))) as $wantindex
        | (first(.[] | select(.info.props."node.name"? == "alsa_output.usb-Sennheiser_BTD_700_09B88CA9F6AC9AAB3C08-02.analog-stereo")) // {}) as $sink
        | ($sink.id // "") as $sinkid
        | ((($sink.info.params.Props // []) | map(select(has("mute"))) | (.[0].mute // false))) as $mute
        | "\($cardid) \($wantindex) \($activeprofile | gsub(" "; "_")) \($sinkid) \($mute)"
      '

      fix() {
        local cardid wantindex activeprofile sinkid mute
        read -r cardid wantindex activeprofile sinkid mute < <(pw-dump | jq -r "$filter")
        [ -n "$cardid" ] || return 0
        if [ "$activeprofile" != "output:analog-stereo+input:mono-fallback" ] && [ "$wantindex" != "-1" ]; then
          wpctl set-profile "$cardid" "$wantindex"
        fi
        if [ -n "$sinkid" ] && [ "$mute" = true ]; then
          wpctl set-mute "$sinkid" 0
        fi
      }

      fix
      # See mute-led-sync: ignore Client churn from our own pw-dump/wpctl calls.
      pw-dump --monitor \
        | jq --unbuffered -c 'select(any(.[]; .type? | IN("PipeWire:Interface:Node", "PipeWire:Interface:Device", "PipeWire:Interface:Metadata"))) | 1' \
        | while IFS= read -r _; do fix; done
    '';
  };
in {
  imports =
    [
      ../../modules/home-manager/default.nix
      (builtins.fromJSON (builtins.readFile ./home-options.json))
    ]
    ++ lib.optional (!osConfig.stylix.enable) inputs.stylix.homeModules.stylix;
  icy = {
    inherit (m) personalSecrets;

    internal.core.enable = true;
    user.name = m.username;
    git = {
      name = m.gitName;
      email = m.gitEmail;
      signing = m.signing;
    };
  };
  home.stateVersion = lib.mkForce m.stateVersion;
  home.packages = [pkgs.claude-code];
  programs.gpg.enable = true;
  # Repository access and the separately chosen signing policy remain usable
  # even when the optional personal Git/GitHub feature profile is disabled.
  programs.git = {
    enable = true;
    lfs.enable = true;
    settings.user = {
      name = m.gitName;
      email = m.gitEmail;
    };
    signing = {
      key = "5A498FB9128625874A0B890B14358C8CEB5D568B";
      format = "openpgp";
      signByDefault = m.signing;
    };
  };
  programs.pay-respects.enable = lib.mkIf (!m.personalSecrets) (lib.mkForce false);
  # Lid close triggers suspend-then-hibernate (see configuration.nix); lock
  # the screen first via the same gate-invalidating command the manual lock
  # keybind uses, so a lid-close lock behaves identically to a manual one.
  services.swayidle = {
    enable = true;
    events = {
      before-sleep = config.my.hm.niri.lockCommandDaemonized;
      after-resume = "${pkgs.writeShellScript "niri-relink-dp9-and-12" ''
        sleep 3
        ${pkgs.niri}/bin/niri msg output DP-9 off
        ${pkgs.niri}/bin/niri msg output DP-12 off
        sleep 1
        ${pkgs.niri}/bin/niri msg output DP-9 on
        ${pkgs.niri}/bin/niri msg output DP-12 on
      ''}";
    };
  };
  services.gpg-agent = {
    enable = true;
    pinentry.package = lib.mkDefault pkgs.pinentry-curses;
  };

  systemd.user.services.mute-led-sync = {
    Unit = {
      Description = "Mirror PipeWire default sink/source mute onto the ALC257 switches the mute/micmute LEDs are bound to";
      After = ["wireplumber.service"];
      PartOf = ["wireplumber.service"];
    };
    Service = {
      ExecStart = "${muteLedSync}/bin/mute-led-sync";
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = ["wireplumber.service"];
  };

  systemd.user.services.btd700-guard = {
    Unit = {
      Description = "Force the Sennheiser BTD 700 back to its stereo+mic profile and keep it unmuted";
      After = ["wireplumber.service"];
      PartOf = ["wireplumber.service"];
    };
    Service = {
      ExecStart = "${btd700Guard}/bin/btd700-guard";
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = ["wireplumber.service"];
  };

  my.hm.helium.enable = true;

  my.hm.niri.defaultBrowser = ["${config.my.hm.helium.pkg}/bin/helium" "--profile-directory=Default"];

  # This is so stupid, but apparently it sometimes forgets mappings... And I cannot match based on names or manufacturers...
  programs.niri.settings.outputs =
    lib.genAttrs ["DP-10" "DP-13"] (_: {
      enable = true;
      mode = {
        width = 1920;
        height = 1080;
        refresh = 60.0;
      };
      position = {
        x = 0;
        y = 0;
      };
    })
    // lib.genAttrs ["DP-9" "DP-12"] (_: {
      enable = true;
      focus-at-startup = true;
      mode = {
        width = 2560;
        height = 1440;
        refresh = 239.97;
      };
      position = {
        x = 1920;
        y = 0;
      };
    })
    // lib.genAttrs ["DP-11" "DP-8"] (_: {
      enable = true;
      mode = {
        width = 1920;
        height = 1080;
        refresh = 60.0;
      };
      position = {
        x = 4480;
        y = 0;
      };
    })
    // {
      "eDP-1" = {
        enable = true;
        mode = {
          width = 1920;
          height = 1200;
          refresh = 60.001;
        };
        position = {
          x = 0;
          y = 1080;
        };
      };
    };
}
