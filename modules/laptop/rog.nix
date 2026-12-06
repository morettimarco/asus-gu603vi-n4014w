{ pkgs, ... }:

let
  # WORKAROUND(asusd-aura-no-resume): see workarounds.json.
  # asusd never runs its keyboard resume task (the call is commented out
  # upstream), so nothing re-sends the LED mode after sleep. Setting LedMode
  # also re-applies asusd's stored brightness, which can be stale, so the live
  # value is written back afterwards. Brightness 0 is left alone: it is either
  # the user's choice or PowerDevil's idle blanking, which it undoes on input.
  auraReapply = pkgs.writeShellApplication {
    name = "aura-reapply";
    runtimeInputs = with pkgs; [ coreutils gnugrep systemd ];
    text = ''
      sleep 2  # let the keyboard's USB controller settle after resume
      aura=$(busctl --system --list tree xyz.ljones.Asusd | grep '^/xyz/ljones/aura/' | head -n1)
      brightness=$(busctl --system get-property xyz.ljones.Asusd "$aura" xyz.ljones.Aura Brightness | cut -d' ' -f2)
      mode=$(busctl --system get-property xyz.ljones.Asusd "$aura" xyz.ljones.Aura LedMode | cut -d' ' -f2)
      if [ "$brightness" = 0 ]; then
        echo "aura-reapply: brightness is 0, leaving it (mode $mode)"
        exit 0
      fi
      busctl --system set-property xyz.ljones.Asusd "$aura" xyz.ljones.Aura LedMode u "$mode"
      busctl --system set-property xyz.ljones.Asusd "$aura" xyz.ljones.Aura Brightness u "$brightness"
      # UPower caches brightness and PowerDevil reads that cache, so tell it too.
      busctl --system call org.freedesktop.UPower /org/freedesktop/UPower/KbdBacklight org.freedesktop.UPower.KbdBacklight SetBrightness i "$brightness"
      echo "aura-reapply: re-sent mode $mode at brightness $brightness"
    '';
  };

  # WORKAROUND(asus-lid-wake-prw): see workarounds.json.
  # The firmware routes lid and power button events through GPE 0x02 but gives
  # LID0 no _PRW, so Linux leaves that GPE unarmed in s2idle and only USB input
  # can wake the laptop. Add the missing _PRW with an ACPI table in early boot.
  # The cpio must stay uncompressed for the kernel to find the table in it.
  acpiLidWake = pkgs.runCommand "acpi-lid-wake.cpio"
    { nativeBuildInputs = with pkgs; [ acpica-tools cpio ]; }
    ''
      cat > lidwake.asl <<'EOF'
      DefinitionBlock ("", "SSDT", 2, "FIXUP", "LIDWAKE", 0x00000001)
      {
          External (\_SB.PC00.LPCB.LID0, DeviceObj)

          Scope (\_SB.PC00.LPCB.LID0)
          {
              Name (_PRW, Package (0x02) { 0x02, Zero })
          }
      }
      EOF
      iasl lidwake.asl
      mkdir -p kernel/firmware/acpi
      cp lidwake.aml kernel/firmware/acpi/
      find kernel | LC_ALL=C sort | cpio -o -H newc --reproducible > "$out"
    '';
in
{
  # WORKAROUND(asus-lid-wake-prw): see acpiLidWake above.
  boot.initrd.prepend = [ "${acpiLidWake}" ];

  # --- ASUS ROG daemon (fan profiles, keyboard LEDs, charge limit) ---
  services.asusd.enable = true;

  # WORKAROUND(asusd-aura-no-resume): runs in sleep-actions.service on wake.
  # `|| true` because a failed LED refresh must not fail the unit's stop.
  powerManagement.resumeCommands = "${auraReapply}/bin/aura-reapply || true";

  # WORKAROUND(asus-shutdown-no-restart): see workarounds.json.
  # asus-shutdown is a long-running daemon that defers exit until the EC
  # shutdown write is safe — by design it ignores SIGTERM until real
  # shutdown.target, and the unit ships with SendSIGKILL=no so systemd
  # never escalates. nixos-rebuild's default restart-on-switch therefore
  # leaves a stuck old process in the cgroup, fails the new start with
  # "Will not start SendSIGKILL=no service ... while processes exist",
  # and the whole switch exits non-zero. Leave the running instance
  # alone across switches; it'll be picked up fresh on next boot.
  systemd.services.asus-shutdown = {
    restartIfChanged = false;
    stopIfChanged = false;
  };

  # --- GPU mode switching (Eco / Standard / Ultimate) ---
  # asusd does it, no supergfxd: `asusctl armoury set dgpu_disable 0|1` and
  # `asusctl armoury set gpu_mux_mode 0|1` queue the change, and the
  # asus-shutdown service applies it at the next shutdown. supergfxd is
  # deprecated upstream; on current systemd it can't read logind sessions
  # (class "manager"), so switches that wait for a logout time out
  # halfway, and in MUX mode it offers no way back.
  environment.systemPackages = with pkgs; [
    asusctl        # CLI for asusd (profiles, LEDs, GPU attributes, etc.)
  ];
}
