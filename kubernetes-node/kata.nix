{ config, pkgs, lib, ... }:
let
  cfg = config.services.kata-containers;

  # nixpkgs kata-runtime ships the shim v2 binary plus default configuration
  # files already patched to point at the nix-provided qemu_kvm, virtiofsd and
  # kata-images (guest kernel + rootfs), for both x86_64-linux and
  # aarch64-linux.
  kataRuntime = pkgs.kata-runtime;
  kataImages = kataRuntime.passthru.kata-images;

  isX86_64 = pkgs.stdenv.hostPlatform.isx86_64;

  # The shim binary is hypervisor-agnostic: it derives the hypervisor and the
  # configuration file from its own argv[0] (containerd-shim-kata-fc-v2 ->
  # firecracker + configuration-fc.toml), the same way nixpkgs symlinks
  # containerd-shim-kata-qemu-v2 / containerd-shim-kata-clh-v2.
  kataFcShim = pkgs.runCommand "containerd-shim-kata-fc-v2" { } ''
    mkdir -p $out/bin
    ln -s ${kataRuntime}/bin/containerd-shim-kata-v2 $out/bin/containerd-shim-kata-fc-v2
  '';

  runtimeClassYaml = handler: ''
    apiVersion: node.k8s.io/v1
    kind: RuntimeClass
    metadata:
      name: ${handler}
      labels:
        app.kubernetes.io/managed-by: nixos-kubernetes-node
    handler: ${handler}
  '';
in
with lib;
{
  options.services.kata-containers = {
    enable = mkOption {
      default = false;
      type = types.bool;
      description = ''
        Enable Kata Containers on this node: installs the kata shim v2, wires a
        runtime handler into containerd (QEMU hypervisor, runtime_type
        io.containerd.kata.v2) and writes a matching RuntimeClass manifest to
        /etc/kubernetes/runtimeclasses/. Pods opt in with
        `runtimeClassName: <runtimeHandler>`. Works on x86_64 and aarch64
        (RPI 5: needs recent firmware booting at EL2 so that /dev/kvm exists;
        the bcm2712 kernel has CONFIG_KVM=y).
      '';
    };
    runtimeHandler = mkOption {
      default = "kata";
      type = types.str;
      description = ''containerd runtime handler / RuntimeClass name for the QEMU-based kata runtime.'';
    };
    adminKubeconfig = mkOption {
      default = null;
      type = types.nullOr types.path;
      description = ''
        Admin kubeconfig used by a oneshot service to `kubectl apply` the
        RuntimeClass manifests under /etc/kubernetes/runtimeclasses/.
        When null, apply them once manually with kubectl.
      '';
    };
    firecracker = {
      enable = mkOption {
        default = false;
        type = types.bool;
        description = ''
          Additionally register a Firecracker-backed kata runtime
          (runtime_type io.containerd.kata-fc.v2, x86_64 only). Firecracker
          needs the rootfs as a block device, so this runtime uses the
          devmapper snapshotter: a thin pool named `devmapperPoolName` must
          exist, e.g.
          `pvcreate /dev/sda3 && vgcreate containerd /dev/sda3 && lvcreate --type thin-pool -l 100%FREE -n thinpool containerd`.
        '';
      };
      runtimeHandler = mkOption {
        default = "kata-fc";
        type = types.str;
        description = ''containerd runtime handler / RuntimeClass name for the Firecracker-based kata runtime.'';
      };
      devmapperPoolName = mkOption {
        default = "containerd-thinpool";
        type = types.str;
        description = ''Device-mapper thin pool (vg-lv name) backing the devmapper snapshotter used by the kata-fc runtime.'';
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.firecracker.enable || isX86_64;
        message = "services.kata-containers.firecracker.enable requires an x86_64 host (Firecracker); on aarch64 (RPI 5) use the default QEMU hypervisor.";
      }
    ];

    environment.systemPackages = [ kataRuntime ]
      ++ optionals cfg.firecracker.enable [ pkgs.firecracker ];

    # Kata reads its configuration from /etc/kata-containers first. Point it
    # at the nixpkgs-provided defaults (patched to the nix qemu_kvm / virtiofsd
    # / kata-images paths). configuration.toml is what the plain
    # containerd-shim-kata-v2 reads; configuration-qemu.toml what the
    # -qemu- symlink reads.
    environment.etc = {
      "kata-containers/configuration.toml".source =
        "${kataRuntime}/share/defaults/kata-containers/configuration-qemu.toml";
      "kata-containers/configuration-qemu.toml".source =
        "${kataRuntime}/share/defaults/kata-containers/configuration-qemu.toml";
      "kubernetes/runtimeclasses/${cfg.runtimeHandler}.yaml".text = runtimeClassYaml cfg.runtimeHandler;
    } // optionalAttrs cfg.firecracker.enable {
      "kata-containers/configuration-fc.toml".text = ''
        [hypervisor.fc]
        path = "${pkgs.firecracker}/bin/firecracker"
        kernel = "${kataImages}/share/kata-containers/vmlinux.container"
        image = "${kataImages}/share/kata-containers/kata-containers.img"
      '';
      "kubernetes/runtimeclasses/${cfg.firecracker.runtimeHandler}.yaml".text =
        runtimeClassYaml cfg.firecracker.runtimeHandler;
    };

    # KVM: on x86_64 the vendor module is needed in addition to kvm; on
    # aarch64 (RPI 5) the kvm module exposes /dev/kvm when the firmware boots
    # at EL2.
    boot.kernelModules = [ "kvm" ] ++ optionals isX86_64 [ "kvm-intel" "kvm-amd" ];

    # containerd must find the shim binaries in its PATH. dmsetup (lvm2) is
    # needed by the devmapper snapshotter for kata-fc.
    systemd.services.containerd.path = mkIf (config.services.containerd.enable or false) (mkAfter (
      [ kataRuntime ] ++ optionals cfg.firecracker.enable [ kataFcShim pkgs.lvm2 ]
    ));

    # Apply the RuntimeClass manifests once the API server is reachable.
    systemd.services.kata-runtimeclass-apply = mkIf (cfg.adminKubeconfig != null) {
      description = "Apply kata RuntimeClass manifests to the cluster";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" "kubelet.service" ];
      wants = [ "network-online.target" ];
      path = [ pkgs.kubectl ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "10s";
        ExecStart = "${pkgs.kubectl}/bin/kubectl --kubeconfig ${cfg.adminKubeconfig} apply -f /etc/kubernetes/runtimeclasses/";
      };
    };
  };
}
