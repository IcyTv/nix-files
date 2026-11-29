{
  pkgs,
  config,
  lib,
  ...
}: let
  # Invalidate the shared fingerprint gate before locking, so sudo/polkit
  # fall back to requiring a real auth again after a lock, matching the
  # swaylock/greetd invalidation in modules/nixos/pam-security.nix.
  # /run/fprint-gate is that module's fprintGateDir; kept as a literal here
  # too since this module isn't peregrine-specific. Writing a world-writable
  # ".closed" marker (rather than deleting the stamp) sidesteps needing
  # delete permission on a file that may be owned by a different uid (e.g.
  # polkitd's unprivileged "polkituser") -- see pam-security.nix for why.
  invalidateFprintGate = ''
    f="/run/fprint-gate/$(${pkgs.coreutils}/bin/id -un).closed"
    : > "$f" 2>/dev/null || true
    ${pkgs.coreutils}/bin/chmod 666 "$f" 2>/dev/null || true
  '';
  lockScreen = pkgs.writeShellScript "niri-lock-screen" ''
    ${invalidateFprintGate}
    exec ${pkgs.frostguard}/bin/frostguard
  '';
  # swayidle's before-sleep/lock hooks must return promptly, so swaylock has
  # to fork into the background instead of blocking like the keybind variant.
  lockScreenDaemonized = pkgs.writeShellScript "niri-lock-screen-daemonized" ''
    ${invalidateFprintGate}
    exec ${pkgs.frostguard}/bin/frostguard --daemonize
  '';
in {
  options.my.hm.niri.enable = lib.mkEnableOption "Niri Wayland compositor home-manager configuration";

  options.my.hm.niri.lockCommand = lib.mkOption {
    type = lib.types.str;
    readOnly = true;
    default = "${lockScreen}";
    description = "Invalidates the fingerprint grace gate, then locks the screen (foreground; for keybinds).";
  };

  options.my.hm.niri.lockCommandDaemonized = lib.mkOption {
    type = lib.types.str;
    readOnly = true;
    default = "${lockScreenDaemonized}";
    description = "Same as lockCommand, but backgrounds locking app immediately (for swayidle's before-sleep/lock hooks).";
  };

  options.my.hm.niri.defaultBrowser = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default =
      if config.my.hm.firefox.enable
      then ["${pkgs.firefox}/bin/firefox"]
      else if config.my.hm.helium.enable
      then ["${config.my.hm.helium.pkg}/bin/helium" "--profile-directory=Default"]
      else null;
    description = "The default browser to open when pressing Mod+B";
  };

  config = lib.mkIf config.my.hm.niri.enable {
    programs.niri.settings = {
      prefer-no-csd = true;
      input = {
        keyboard.xkb = {
          layout = "us";
          variant = "altgr-intl";
          options = "caps:escape_shifted_capslock";
        };
        mouse.accel-profile = "flat";
        focus-follows-mouse = {
          enable = true;
          max-scroll-amount = "10%";
        };
      };

      gestures.hot-corners.enable = false;

      cursor = {
        theme = "WhiteSur-cursors";
        size = 16;
        hide-after-inactive-ms = 1000000;
      };

      layout = {
        gaps = 12;
        center-focused-column = "never";
        background-color = "transparent";
        always-center-single-column = true;
        empty-workspace-above-first = true;

        preset-column-widths = [
          {proportion = 1.0 / 3.0;}
          {proportion = 1.0 / 2.0;}
          {proportion = 2.0 / 3.0;}
          {proportion = 1.0;}
        ];
        default-column-width.proportion = 2.0 / 3.0;

        focus-ring.enable = false;

        # Match Subniri's neo-widgets palette and surface geometry.
        border = {
          enable = true;
          width = 2;
          active.color = "#404040";
          inactive.color = "#000000";
          urgent.color = "#FF5454";
        };

        shadow = {
          enable = true;
          softness = 0;
          spread = 0;
          offset = {
            x = 4;
            y = 4;
          };
          draw-behind-window = false;
          color = "#000000";
          inactive-color = "#000000";
        };

        tab-indicator = {
          corner-radius = 3;
          active.color = "#FF8ACD";
          inactive.color = "#000000";
          urgent.color = "#FF5454";
        };

        insert-hint.display.color = "#8AF1FF80";
      };

      hotkey-overlay.skip-at-startup = true;
      spawn-at-startup = [
        {
          sh = "dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP=niri";
        }
      ];
      screenshot-path = "~/Pictures/Screenshots/screenshot-%Y%m%d-%H-%M-%S.png";

      window-rules = [
        {
          matches = [
            {
              app-id = "firefox$";
              title = "^Picture-in-Picture$";
            }
          ];
          open-floating = true;
        }
        {
          geometry-corner-radius = {
            bottom-left = 3.0;
            bottom-right = 3.0;
            top-left = 3.0;
            top-right = 3.0;
          };
          clip-to-geometry = true;
        }
        {
          # Focused windows look pressed down, like Subniri's neo buttons.
          matches = [{is-focused = true;}];
          shadow.enable = false;
        }
        {
          matches = [
            {
              app-id = "^Spotify$";
              at-startup = true;
            }
          ];
          open-on-output = "HDMI-A-1";
        }
        {
          matches = [
            {
              app-id = "^discord$";
              at-startup = true;
            }
          ];
          open-on-output = "HDMI-A-1";
        }
        {
          matches = [
            {app-id = "^kitty$";}
          ];
          open-maximized = true;
        }
        {
          matches = [
            {app-id = "^com.mitchellh.ghostty$";}
          ];
          open-maximized = true;
          opacity = 1.0;
        }
        {
          matches = [
            {app-id = "^firefox-yes$";}
          ];
          open-maximized = true;
        }
        {
          matches = [
            {
              app-id = "^steam$";
              title = "^notificationtoasts";
            }
          ];
          open-focused = false;
          default-floating-position = {
            x = 8;
            y = 8;
            relative-to = "top-right";
          };
          block-out-from = "screencast";
        }
        {
          matches = [
            {
              app-id = "^steam_app.*";
              is-floating = false;
            }
          ];
          open-fullscreen = true;
        }
      ];
      layer-rules = [
        {
          matches = [
            {namespace = "^swww-daemon$";}
          ];
          place-within-backdrop = true;
        }
      ];

      binds =
        {
          "Mod+Shift+Slash".action.show-hotkey-overlay = {};

          "Mod+Return".action.spawn =
            if config.my.hm.ghostty.enable
            then ["ghostty"]
            else if config.my.hm.kitty.enable
            then ["kitty"]
            else throw "Configuration Error: Either kitty or ghostty need to be enabled";
          "Mod+Space".action.spawn = ["subniri" "launcher" "open"];
          "Mod+B".action.spawn = config.my.hm.niri.defaultBrowser;
          "Mod+E".action.spawn = ["thunar"];
          "Mod+Alt+L".action.spawn = [config.my.hm.niri.lockCommand];

          "XF86AudioRaiseVolume" = {
            action.spawn = [
              "${pkgs.wireplumber}/bin/wpctl"
              "set-volume"
              "@DEFAULT_AUDIO_SINK@"
              "0.01+"
            ];
            allow-when-locked = true;
          };
          "XF86AudioLowerVolume" = {
            action.spawn = [
              "${pkgs.wireplumber}/bin/wpctl"
              "set-volume"
              "@DEFAULT_AUDIO_SINK@"
              "0.01-"
            ];
            allow-when-locked = true;
          };
          "XF86AudioMute" = {
            action.spawn = [
              "${pkgs.wireplumber}/bin/wpctl"
              "set-mute"
              "@DEFAULT_AUDIO_SINK@"
              "toggle"
            ];
            allow-when-locked = true;
          };
          "XF86AudioMicMute" = {
            action.spawn = [
              "${pkgs.wireplumber}/bin/wpctl"
              "set-mute"
              "@DEFAULT_AUDIO_SOURCE@"
              "toggle"
            ];
            allow-when-locked = true;
          };
          "XF86MonBrightnessUp" = {
            action.spawn = [
              "${pkgs.brightnessctl}/bin/brightnessctl"
              "set"
              "5%+"
            ];
            allow-when-locked = true;
          };
          "XF86MonBrightnessDown" = {
            action.spawn = [
              "${pkgs.brightnessctl}/bin/brightnessctl"
              "set"
              "5%-"
            ];
            allow-when-locked = true;
          };
          # "XF86AudioNext" = {
          #   action.spawn = [
          #     "${pkgs.subniri}/bin/subniri"
          #     "player"
          #     "next"
          #   ];
          #   allow-when-locked = true;
          # };
          # "XF86AudioPrev" = {
          #   action.spawn = [
          #     "${pkgs.subniri}/bin/subniri"
          #     "player"
          #     "cycle"
          #   ];
          #   allow-when-locked = true;
          # };
          # "XF86AudioPlay" = {
          #   action.spawn = [
          #     "${pkgs.subniri}/bin/subniri"
          #     "player"
          #     "play-pause"
          #   ];
          #   allow-when-locked = true;
          # };

          "Mod+O".action.toggle-overview = {};
          "Mod+Q" = {
            action.close-window = {};
            repeat = false;
          };

          "Mod+H".action.focus-column-left = {};
          "Mod+L".action.focus-column-right = {};

          "Mod+Ctrl+H".action.move-column-left-or-to-monitor-left = {};
          "Mod+Ctrl+L".action.move-column-right-or-to-monitor-right = {};

          "Mod+J".action.focus-window-or-workspace-down = {};
          "Mod+K".action.focus-window-or-workspace-up = {};

          "Mod+Ctrl+J".action.move-window-down-or-to-workspace-down = {};
          "Mod+Ctrl+K".action.move-window-up-or-to-workspace-up = {};

          "Mod+Shift+H".action.focus-monitor-left = {};
          "Mod+Shift+J".action.focus-workspace-down = {};
          "Mod+Shift+K".action.focus-workspace-up = {};
          "Mod+Shift+L".action.focus-monitor-right = {};

          "Mod+Alt+K".action.move-workspace-up = {};
          "Mod+Alt+J".action.move-workspace-down = {};

          "Mod+BracketLeft".action.consume-or-expel-window-left = {};
          "Mod+BracketRight".action.consume-or-expel-window-right = {};

          "Mod+R".action.switch-preset-column-width = {};
          "Mod+Shift+R".action.switch-preset-column-width-back = {};
          "Mod+M".action.maximize-column = {};
          "Mod+F".action.fullscreen-window = {};

          "Mod+C".action.center-column = {};
          "Mod+Ctrl+C".action.center-visible-columns = {};

          "Mod+Minus".action.set-column-width = "-10%";
          "Mod+Plus".action.set-column-width = "+10%";

          "Mod+V".action.toggle-window-floating = {};
          "Mod+Shift+V".action.switch-focus-between-floating-and-tiling = {};

          "Mod+W".action.toggle-column-tabbed-display = {};

          "Print".action.screenshot = {};
          "Ctrl+Print".action.screenshot-screen = {};
          "Alt+Print".action.screenshot-window = {};
          # Fn+F10 on the P14s Gen 7's EU keyboard - a dedicated duplicate of Print.
          "XF86Launch7".action.screenshot = {};

          "Mod+Escape" = {
            allow-inhibiting = false;
            action.toggle-keyboard-shortcuts-inhibit = {};
          };
          "Ctrl+Alt+Delete".action.quit = {};

          "Mod+Shift+P".action.power-off-monitors = {};
        }
        // (lib.listToAttrs (
          builtins.concatMap (i: [
            {
              name = "Mod+${toString i}";
              value = {
                action.focus-workspace = i;
              };
            }
            {
              name = "Mod+Shift+${toString i}";
              value = {
                action.move-window-to-workspace = i;
              };
            }
          ]) (lib.range 1 9)
        ));
    };

    home.packages = [
      pkgs.xwayland-satellite
      pkgs.dex
    ];
  };
}
