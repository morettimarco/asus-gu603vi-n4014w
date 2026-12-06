{ config, ... }:

{
  # --- Graphics (32-bit support required for Steam/Proton) ---
  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  # --- NVIDIA driver ---
  services.xserver.videoDrivers = [ "modesetting" "nvidia" ];

  # Load the NVIDIA driver in the initrd, next to i915. In MUX (Ultimate)
  # mode the panel is wired to the RTX and i915 has no output, so without
  # this the LUKS password prompt (Plymouth) has no screen to draw on.
  # The GSP firmware comes along, so the initrd grows from ~58 MB to
  # ~130 MB. Hybrid mode is unaffected: the RTX still suspends when idle.
  boot.initrd.kernelModules = [ "nvidia" "nvidia_modeset" "nvidia_drm" ];

  hardware.nvidia = {
    modesetting.enable = true;

    # Open kernel modules (recommended for Ada Lovelace / RTX 4070 Max-Q)
    open = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
    nvidiaSettings = true;

    # Dynamic Boost: allows GPU to draw up to 120W (default limit is 80W)
    dynamicBoost.enable = true;

    # Power management
    powerManagement.enable = true;
    powerManagement.finegrained = true;

    # PRIME offload: Intel iGPU for daily use, RTX 4070 Max-Q on demand
    prime = {
      offload = {
        enable = true;
        enableOffloadCmd = true;  # provides `nvidia-offload` wrapper
      };
      # Verified with lspci on actual hardware
      intelBusId = "PCI:0:2:0";
      nvidiaBusId = "PCI:1:0:0";
    };
  };
}
