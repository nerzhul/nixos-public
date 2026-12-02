{ config, pkgs, lib, ... }:
let
    workCfg = config.desktop.work;
in
with lib;
{
  options = {
    desktop.work = {
      enable = mkOption {
        default = false;
        type = with types; bool;
        description = ''Enable work config.'';
      };
    };
  };
  config = mkIf workCfg.enable {
    services.udev.packages = [ pkgs.yubikey-personalization ];
    services.tailscale.enable = true;
    environment.systemPackages = with pkgs; [
      mkosi
      kustomize
      gh
      python313Packages.ansible-core
      qemu
      qemu_kvm
      opensc
      ccid
      tailscale
      yq
    ];
  };
}
