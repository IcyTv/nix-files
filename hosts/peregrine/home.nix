{
  config,
  lib,
  pkgs,
  inputs,
  osConfig,
  ...
}: let
  m = builtins.fromJSON (builtins.readFile ./install.json);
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
  # Bridges the Bitwarden browser extension to fprintd/polkit for biometric
  # unlock. Enable "Settings -> Security -> Unlock with biometrics" and
  # "Allow browser integration" inside the app once, for Firefox; Helium's
  # native-messaging manifest is wired declaratively in helium.nix instead,
  # since its non-standard profile directory isn't one Bitwarden auto-detects.
  home.packages = [pkgs.bitwarden-desktop pkgs.claude-code];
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
