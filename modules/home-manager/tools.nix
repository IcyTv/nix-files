{
  pkgs,
  config,
  lib,
  inputs,
  ...
}: {
  options.my.hm.tools.enable = lib.mkEnableOption "Basic home-manager tools";

  config = lib.mkIf config.my.hm.tools.enable {
    programs.btop.enable = true;
    programs.fd = {
      enable = true;
      hidden = true;
    };

    programs.gpg.enable = true;

    services.gpg-agent = {
      enable = true;

      pinentry.package = pkgs.pinentry-curses;

      # Pick the one matching your shell:
      # enableBashIntegration = true;
      enableZshIntegration = true;
      # enableFishIntegration = true;
      enableNushellIntegration = true;
    };

    home.packages = [
      pkgs.openrgb
      pkgs.tldr
      pkgs.wikiman
      pkgs.typst
      pkgs.wl-gammarelay-rs
      pkgs.lsof
      pkgs.crate2nix
      pkgs.kdePackages.okular
      pkgs.btdu
      pkgs.jq
      pkgs.file
      pkgs._7zz
      pkgs.lazygit

      pkgs.man-pages
      pkgs.man-pages-posix

      pkgs.zapzap

      pkgs.simple-scan

      pkgs.ausweisapp

      pkgs.blender

      pkgs.anki-bin
      pkgs.mpv

      pkgs.p7zip
      pkgs.appimage-run

      inputs.project-gen.packages.${pkgs.stdenv.system}.default
    ];

    programs.obsidian.enable = true;
  };
}
