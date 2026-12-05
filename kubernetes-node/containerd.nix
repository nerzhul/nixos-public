{ config, pkgs, lib, ... }:
let
  cfg = config.services.containerd;
  b64 = import ../util/base64.nix { inherit lib; };

  # Provided by ./kata.nix (imported alongside this module); `or` fallbacks
  # keep this file evaluable on its own.
  kataEnabled = config.services.kata-containers.enable or false;
  kataHandler = config.services.kata-containers.runtimeHandler or "kata";
  kataFcEnabled = config.services.kata-containers.firecracker.enable or false;
  kataFcHandler = config.services.kata-containers.firecracker.runtimeHandler or "kata-fc";
  kataFcPool = config.services.kata-containers.firecracker.devmapperPoolName or "containerd-thinpool";

  registryUpstreams = {
    "docker.io" = "https://registry-1.docker.io";
    "ghcr.io" = "https://ghcr.io";
  };

  mkHostsToml = registry:
    let
      mirror = cfg.registryMirror;
      upstream = registryUpstreams.${registry} or "https://${registry}";
      authB64 = b64.toBase64 "${mirror.username}:${mirror.password}";
      authHeader = lib.optionalString (mirror.username != null && mirror.password != null) ''

      [host."${mirror.url}".header]
        Authorization = ["Basic ${authB64}"]
      '';
    in
      ''
        server = "${upstream}"

        [host."${mirror.url}"]
          capabilities = ["pull", "resolve"]
        ${authHeader}
        [host."${upstream}"]
          capabilities = ["pull", "resolve"]
      '';

  containerd = with pkgs; buildGo126Module rec {
    pname = "containerd";
    # renovate: datasource=github-tags depName=containerd/containerd
    version = "2.4.2";

    # Generate hash like this
    # nix hash to-sri --type sha256 $(nix-prefetch-url --unpack https://github.com/containerd/containerd/archive/v2.4.2.zip)
    src = fetchFromGitHub {
      owner = "containerd";
      repo = "containerd";
      rev = "v${version}";
      hash = "sha256-RP1qn/dlfVCAwe3ZxASStzGZmuYwdUVwfPGG8XByNNk=";
    };

    vendorHash = null;

    nativeBuildInputs = [ go-md2man installShellFiles util-linux ];

    buildInputs = [ ];

    BUILDTAGS = [ "no_btrfs no_zfs" ];

    buildPhase = ''
      runHook preBuild
      patchShebangs .
      make binaries "VERSION=v${version}" "REVISION=${src.rev}"
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm555 bin/* -t $out/bin
      installShellCompletion --bash contrib/autocomplete/ctr
      installShellCompletion --zsh --name _ctr contrib/autocomplete/zsh_autocomplete
      runHook postInstall
    '';

    passthru.tests = { inherit (nixosTests) docker; } // kubernetes.tests;

    meta = with lib; {
      changelog = "https://github.com/containerd/containerd/releases/tag/${src.rev}";
      homepage = "https://containerd.io/";
      description = "A daemon to control runC";
      license = licenses.asl20;
      maintainers = with maintainers; [ offline vdemeester endocrimes ];
      platforms = platforms.linux;
    };
  };
in

with lib;

{
  options = {
    services.containerd = {
      enable = mkOption {
        default = false;
        type = with types; bool;
        description = ''Starts containerd daemon.'';
      };

      nvidiaEnable = mkOption {
        default = false;
        type = with types; bool;
        description = ''Enable nvidia runtime support.'';
      };

      registryMirror = mkOption {
        default = null;
        type = with types; nullOr (submodule {
          options = {
            url = mkOption {
              type = types.str;
              example = "https://harbor.cache.local";
              description = ''URL of the pull-through cache proxy (e.g. Harbor, Dragonfly, Spegel).'';
            };
            username = mkOption {
              default = null;
              type = with types; nullOr str;
              description = ''Optional username for authenticating against the cache proxy.'';
            };
            password = mkOption {
              default = null;
              type = with types; nullOr str;
              description = ''Optional password for authenticating against the cache proxy.'';
            };
            registries = mkOption {
              default = [ "docker.io" "ghcr.io" ];
              type = with types; listOf str;
              description = ''Registries to route through the cache proxy with upstream fallback.'';
            };
          };
        });
        description = ''
          Configure a pull-through cache proxy for container image registries.
          When set, containerd will try the cache proxy first and fall back to
          the upstream registry on failure. Generates hosts.toml files under
          /etc/containerd/certs.d/ and sets registry.config_path accordingly.
        '';
      };
    };
  };
  config = mkIf cfg.enable {
    environment.systemPackages = [ containerd ];
    environment.etc = lib.mkMerge [
      {
        "containerd/config.toml".text = lib.mkForce ''
version = 3
root = '/var/lib/containerd'
state = '/run/containerd'
temp = ""
disabled_plugins = ['io.containerd.snapshotter.v1.aufs']
required_plugins = []
oom_score = 0
imports = []

[grpc]
  address = '/run/containerd/containerd.sock'
  tcp_address = ""
  tcp_tls_ca = ""
  tcp_tls_cert = ""
  tcp_tls_key = ""
  uid = 0
  gid = 0
  max_recv_message_size = 16777216
  max_send_message_size = 16777216

[ttrpc]
  address = ""
  uid = 0
  gid = 0

[debug]
  address = ""
  uid = 0
  gid = 0
  level = ""
  format = ""

[metrics]
  address = ""
  grpc_histogram = false

[plugins]
  [plugins.'io.containerd.cri.v1.images']
    snapshotter = 'overlayfs'
    disable_snapshot_annotations = true
    discard_unpacked_layers = false
    max_concurrent_downloads = 3
    concurrent_layer_fetch_buffer = 0
    image_pull_progress_timeout = '5m0s'
    image_pull_with_sync_fs = false
    stats_collect_period = 10
    use_local_image_pull = false

    [plugins.'io.containerd.cri.v1.images'.pinned_images]
      sandbox = 'registry.k8s.io/pause:3.10'

    [plugins.'io.containerd.cri.v1.images'.registry]
      config_path = "${if cfg.registryMirror != null then "/etc/containerd/certs.d" else ""}"

    [plugins.'io.containerd.cri.v1.images'.image_decryption]
      key_model = 'node'

  [plugins.'io.containerd.cri.v1.runtime']
    enable_selinux = false
    selinux_category_range = 1024
    max_container_log_line_size = 16384
    disable_apparmor = false
    restrict_oom_score_adj = false
    disable_proc_mount = false
    unset_seccomp_profile = ""
    tolerate_missing_hugetlb_controller = true
    disable_hugetlb_controller = true
    device_ownership_from_security_context = false
    ignore_image_defined_volumes = false
    netns_mounts_under_state_dir = false
    enable_unprivileged_ports = true
    enable_unprivileged_icmp = true
    enable_cdi = true
    cdi_spec_dirs = ['/etc/cdi', '/var/run/cdi']
    drain_exec_sync_io_timeout = '0s'
    ignore_deprecation_warnings = []

    [plugins.'io.containerd.cri.v1.runtime'.containerd]
      default_runtime_name = 'runc'
      ignore_blockio_not_enabled_errors = false
      ignore_rdt_not_enabled_errors = false

      [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes]
        [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runc]
          runtime_type = 'io.containerd.runc.v2'
          runtime_path = ""
          pod_annotations = []
          container_annotations = []
          privileged_without_host_devices = false
          privileged_without_host_devices_all_devices_allowed = false
          cgroup_writable = false
          base_runtime_spec = ""
          cni_conf_dir = ""
          cni_max_conf_num = 0
          snapshotter = ""
          sandboxer = 'podsandbox'
          io_type = ""

          [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runc.options]
            BinaryName = ""
            CriuImagePath = ""
            CriuWorkPath = ""
            IoGid = 0
            IoUid = 0
            NoNewKeyring = false
            Root = ""
            ShimCgroup = ""
${optionalString kataEnabled ''
      [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${kataHandler}]
          runtime_type = 'io.containerd.kata.v2'
          runtime_path = ""
          pod_annotations = []
          container_annotations = []
          privileged_without_host_devices = true
          privileged_without_host_devices_all_devices_allowed = false
          cgroup_writable = false
          base_runtime_spec = ""
          cni_conf_dir = ""
          cni_max_conf_num = 0
          snapshotter = 'overlayfs'
          sandboxer = 'podsandbox'
          io_type = ""

          [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${kataHandler}.options]
            ConfigPath = "/etc/kata-containers/configuration.toml"
''}
${optionalString kataFcEnabled ''
      [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${kataFcHandler}]
          runtime_type = 'io.containerd.kata-fc.v2'
          runtime_path = ""
          pod_annotations = []
          container_annotations = []
          privileged_without_host_devices = true
          privileged_without_host_devices_all_devices_allowed = false
          cgroup_writable = false
          base_runtime_spec = ""
          cni_conf_dir = ""
          cni_max_conf_num = 0
          snapshotter = 'devmapper'
          sandboxer = 'podsandbox'
          io_type = ""

          [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${kataFcHandler}.options]
            ConfigPath = "/etc/kata-containers/configuration-fc.toml"
''}
    [plugins.'io.containerd.cri.v1.runtime'.cni]
      bin_dir = ""
      bin_dirs = ['/opt/cni/bin']
      conf_dir = '/etc/cni/net.d'
      max_conf_num = 1
      setup_serially = false
      conf_template = ""
      ip_pref = ""
      use_internal_loopback = false

  [plugins.'io.containerd.differ.v1.erofs']
    mkfs_options = []

  [plugins.'io.containerd.gc.v1.scheduler']
    pause_threshold = 0.02
    deletion_threshold = 0
    mutation_threshold = 100
    schedule_delay = '0s'
    startup_delay = '100ms'

  [plugins.'io.containerd.grpc.v1.cri']
    disable_tcp_service = true
    stream_server_address = '127.0.0.1'
    stream_server_port = '0'
    stream_idle_timeout = '4h0m0s'
    enable_tls_streaming = false

    [plugins.'io.containerd.grpc.v1.cri'.x509_key_pair_streaming]
      tls_cert_file = ""
      tls_key_file = ""

  [plugins.'io.containerd.image-verifier.v1.bindir']
    bin_dir = '/opt/containerd/image-verifier/bin'
    max_verifiers = 10
    per_verifier_timeout = '10s'

  [plugins.'io.containerd.internal.v1.opt']
    path = '/opt/containerd'

  [plugins.'io.containerd.internal.v1.tracing']

  [plugins.'io.containerd.metadata.v1.bolt']
    content_sharing_policy = 'shared'
    no_sync = false

  [plugins.'io.containerd.monitor.container.v1.restart']
    interval = '10s'

  [plugins.'io.containerd.monitor.task.v1.cgroups']
    no_prometheus = false

  [plugins.'io.containerd.nri.v1.nri']
    disable = false
    socket_path = '/var/run/nri/nri.sock'
    plugin_path = '/opt/nri/plugins'
    plugin_config_path = '/etc/nri/conf.d'
    plugin_registration_timeout = '5s'
    plugin_request_timeout = '2s'
    disable_connections = false

  [plugins.'io.containerd.runtime.v2.task']
    platforms = ['${if pkgs.stdenv.hostPlatform.isx86_64 then "linux/amd64" else "linux/arm64/v8"}']

  [plugins.'io.containerd.service.v1.diff-service']
    default = ['walking']
    sync_fs = false

  [plugins.'io.containerd.service.v1.tasks-service']
    blockio_config_file = ""
    rdt_config_file = ""

  [plugins.'io.containerd.shim.v1.manager']
    env = []

  [plugins.'io.containerd.snapshotter.v1.blockfile']
    root_path = ""
    scratch_file = ""
    fs_type = ""
    mount_options = []
    recreate_scratch = false

  [plugins.'io.containerd.snapshotter.v1.devmapper']
    root_path = "${if kataFcEnabled then "/var/lib/containerd/devmapper" else ""}"
    pool_name = "${if kataFcEnabled then kataFcPool else ""}"
    base_image_size = ""
    async_remove = false
    discard_blocks = false
    fs_type = ""
    fs_options = ""

  [plugins.'io.containerd.snapshotter.v1.erofs']
    root_path = ""
    ovl_mount_options = []
    enable_fsverity = false

  [plugins.'io.containerd.snapshotter.v1.native']
    root_path = ""

  [plugins.'io.containerd.snapshotter.v1.overlayfs']
    root_path = ""
    upperdir_label = false
    sync_remove = false
    slow_chown = false
    mount_options = []

  [plugins.'io.containerd.tracing.processor.v1.otlp']

  [plugins.'io.containerd.transfer.v1.local']
    max_concurrent_downloads = 3
    concurrent_layer_fetch_buffer = 0
    max_concurrent_uploaded_layers = 3
    check_platform_supported = false
    config_path = ""

[cgroup]
  path = ""

[timeouts]
  'io.containerd.timeout.bolt.open' = '0s'
  'io.containerd.timeout.cri.defercleanup' = '1m0s'
  'io.containerd.timeout.metrics.shimstats' = '2s'
  'io.containerd.timeout.shim.cleanup' = '5s'
  'io.containerd.timeout.shim.load' = '5s'
  'io.containerd.timeout.shim.shutdown' = '3s'
  'io.containerd.timeout.task.state' = '2s'

[stream_processors]
  [stream_processors.'io.containerd.ocicrypt.decoder.v1.tar']
    accepts = ['application/vnd.oci.image.layer.v1.tar+encrypted']
    returns = 'application/vnd.oci.image.layer.v1.tar'
    path = 'ctd-decoder'
    args = ['--decryption-keys-path', '/etc/containerd/ocicrypt/keys']
    env = ['OCICRYPT_KEYPROVIDER_CONFIG=/etc/containerd/ocicrypt/ocicrypt_keyprovider.conf']

  [stream_processors.'io.containerd.ocicrypt.decoder.v1.tar.gzip']
    accepts = ['application/vnd.oci.image.layer.v1.tar+gzip+encrypted']
    returns = 'application/vnd.oci.image.layer.v1.tar+gzip'
    path = 'ctd-decoder'
    args = ['--decryption-keys-path', '/etc/containerd/ocicrypt/keys']
    env = ['OCICRYPT_KEYPROVIDER_CONFIG=/etc/containerd/ocicrypt/ocicrypt_keyprovider.conf']


${if cfg.nvidiaEnable then ''
accept-nvidia-visible-devices-as-volume-mounts = false
accept-nvidia-visible-devices-envvar-when-unprivileged = true
disable-require = false
supported-driver-capabilities = "compat32,compute,display,graphics,ngx,utility,video"

[nvidia-container-cli]
  environment = []
  ldconfig = "@/sbin/ldconfig.real"
  load-kmods = true
  path = "/usr/local/nvidia/toolkit/nvidia-container-cli"
  root = "/"

[nvidia-container-runtime]
  log-level = "info"
  mode = "auto"
  runtimes = ["runc", "crun"]

  [nvidia-container-runtime.modes]

    [nvidia-container-runtime.modes.cdi]
      annotation-prefixes = ["cdi.k8s.io/"]
      default-kind = "management.nvidia.com/gpu"
      spec-dirs = ["/etc/cdi", "/var/run/cdi"]

    [nvidia-container-runtime.modes.csv]
      mount-spec-path = "/etc/nvidia-container-runtime/host-files-for-container.d"

[nvidia-container-runtime-hook]
  path = "/usr/local/nvidia/toolkit/nvidia-container-runtime-hook"
  skip-mode-detection = true

[nvidia-ctk]
  path = "/usr/local/nvidia/toolkit/nvidia-ctk"

[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.nvidia]
  privileged_without_host_devices = false
  runtime_engine = ""
  runtime_root = ""
  runtime_type = "io.containerd.runc.v2"
  [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.nvidia.options]
    BinaryName = "${pkgs.nvidia-container-toolkit}/bin/nvidia-container-runtime"
'' else ""}
      '';
      }
      (lib.mkIf (cfg.registryMirror != null) (
        lib.listToAttrs (map (reg: {
          name = "containerd/certs.d/${reg}/hosts.toml";
          value.text = mkHostsToml reg;
        }) cfg.registryMirror.registries)
      ))
    ];

    boot.kernel = {
      sysctl = {
        "net.ipv4.ip_forward" = true;
      };
    };

    systemd.services.containerd = {
      enable = true;
      description = "containerd container runtime";
      wantedBy = [ "multi-user.target" ];
      documentation = [ "https://containerd.io" ];
      after = [ "network.target" ];
      path = [ pkgs.runc pkgs.nvidia-container-toolkit ];

      serviceConfig = {
        ExecStartPre = "${pkgs.kmod}/bin/modprobe overlay";
        ExecStart = "${containerd}/bin/containerd --config /etc/containerd/config.toml";
        Restart = "always";
        RestartSec = 5;
        Delegate = "yes";
        KillMode = "process";
        OOMScoreAdjust = -999;
        LimitNOFILE = 1048576;
        # Having non-zero Limit*s causes performance problems due to accounting overhead
        # in the kernel. We recommend using cgroups to do container-local accounting.
        LimitNPROC = "infinity";
        LimitCORE = "infinity";
      };
    };
  };
}
