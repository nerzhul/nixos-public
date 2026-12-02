{ config, pkgs, lib, ... }:
with lib;

{
  # Remember that both SSH private key and public key must be present to make this work
  services.gnome.gnome-keyring.enable = true;
  security = {
    pam.services = {
      login = {
        # startSession = true;
        enableGnomeKeyring = true;
      };
    };
    polkit = {
      enable = true;
    };
  };

  services.pcscd.enable = true;
  services.udev.packages = with pkgs; [ yubikey-personalization libu2f-host ];
  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };
  environment.systemPackages = with pkgs; [
    yubico-piv-tool
    yubikey-manager
  ];
}
