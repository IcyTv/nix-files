{
  inputs,
  lib,
  pkgs,
  config,
  ...
}: let
  m = builtins.fromJSON (builtins.readFile ./install.json);
in {
  imports = [
    ../../modules/nixos/default.nix
    ../../installer/hibernation.nix
    ./hardware-configuration.nix
    ./hardware-options.nix
    ./disk-config.nix
    (builtins.fromJSON (builtins.readFile ./system-options.json))
    (builtins.fromJSON (builtins.readFile ./resume.json))
  ];

  config = {
    icy = {
      internal.core.enable = true;
      user.name = m.username;
      repository = "/etc/nixos/nix-files";
      sharedRepository = true;
    };

    icy.internal.pamSecurity = {
      enable = true;
      howdy = {
        enable = true;
        videoDevice = "/dev/video2"; # confirmed IR-capable node
      };
    };

    # Keep the Sennheiser BTD 700 on its stereo-only profile (see the script).
    services.pipewire.wireplumber = {
      extraScripts."btd700.lua" = builtins.readFile ./wireplumber/btd700.lua;
      extraConfig."90-btd700" = {
        "wireplumber.components" = [
          {
            name = "btd700.lua";
            type = "script/lua";
            provides = "custom.btd700";
          }
        ];
        "wireplumber.profiles".main."custom.btd700" = "required";
      };
    };

    services.hardware.bolt.enable = true;
    services.fwupd.enable = true;

    hardware.nfc-nci.enable = true;
    services.pcscd.enable = true;

    # logind treats the system as "docked" whenever more than one display is
    # connected (e.g. an external monitor through the dock's DP output), not
    # just when a real docking-station sysfs entry is present -- so this
    # covers any dock that exposes a working display, not only the current
    # one. Closing the lid while docked should just let the external
    # monitor(s) keep running; only fall back to suspending when truly
    # undocked.
    services.logind.settings.Login = {
      HandleLidSwitch = "suspend-then-hibernate";
      HandleLidSwitchExternalPower = "suspend-then-hibernate";
      HandleLidSwitchDocked = "ignore";
    };
    systemd.sleep.settings.Sleep.HibernateDelaySec = "30min";

    networking.hostName = m.hostname;
    time.timeZone = lib.mkForce m.timezone;
    i18n.defaultLocale = lib.mkForce m.locale;
    boot.loader.limine = {
      enable = true;
      efiSupport = true;
    };
    boot.loader.efi.canTouchEfiVariables = true;
    boot.loader.limine.secureBoot.enable = true;
    boot.kernelPackages = pkgs.linuxPackages.extend (final: prev: {
      # nxp-pn5xx's own `install` target hand-copies the .ko instead of
      # going through Kbuild's `modules_install`, so it never gets
      # stripped/signed -- which nixpkgs' module aggregator now requires
      # of every entry in boot.extraModulePackages (it concatenates a
      # per-module kmodigest .cer onto modules.cer for all of them).
      # https://github.com/NixOS/nixpkgs/issues/575192
      nxp-pn5xx = prev.nxp-pn5xx.overrideAttrs (_: {
        installPhase = ''
          runHook preInstall
          make $makeFlags -C ${final.kernel.dev}/lib/modules/${final.kernel.modDirVersion}/build M="$PWD" modules_install
          runHook postInstall
        '';
      });
    });
    # boot.initrd.systemd.enable = true;
    users.users.root.hashedPassword = "!";
    users.users.${m.username}.uid = 1000;
    home-manager.users.${m.username} = import ./home.nix;
    environment.pathsToLink = ["/share/applications" "/share/xdg-desktop-portal"];
    system.stateVersion = m.stateVersion;
  };
}
