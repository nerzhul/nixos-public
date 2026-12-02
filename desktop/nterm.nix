{ config, pkgs, lib, ... }:
let
  nterm = pkgs.rustPlatform.buildRustPackage rec {
    pname = "nterm";
    version = "0.2.0";

    src = pkgs.fetchFromGitHub {
      owner = "nerzhul";
      repo = "nterm";
      rev = "44e2312f8ecf8f56ee566604a391be91d94d81a0";
      hash = "sha256-NttG0TuBCOkHmZVvx28vpj8e6Jc6NML5qE8nUjcEZns=";
    };

    cargoHash = "sha256-PuB4zIjfHIzXN2ld3veQ+VOiWdDPq5kAAug06/Kv/Bc=";

    nativeBuildInputs = with pkgs; [
      pkg-config
      wrapGAppsHook4
    ];

    buildInputs = with pkgs; [
      gtk4
      vte-gtk4
      glib
    ];

    postInstall = ''
      install -Dm644 data/nterm.desktop $out/share/applications/nterm.desktop
      install -Dm644 data/terminal.svg $out/share/icons/hicolor/scalable/apps/nterm.svg
    '';

    meta = with lib; {
      description = "A modern terminal emulator based on GTK4 and VTE";
      homepage = "https://github.com/nerzhul/nterm";
      license = licenses.mit;
      maintainers = [ ];
      mainProgram = "nterm";
    };
  };
in
{
  environment.systemPackages = [ nterm ];
}
