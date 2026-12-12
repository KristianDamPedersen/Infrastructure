{
  flake.nixosModules.wifi-watchdog =
    { pkgs, ... }:
    let
      router = "192.168.111.1";

      watchdog = pkgs.writeShellApplication {
        name = "wifi-watchdog";
        runtimeInputs = with pkgs; [
          iputils
          kmod
          systemd
          coreutils
        ];
        text = ''
          state=/var/lib/wifi-watchdog
          fails=$(cat "$state/fails" 2>/dev/null || echo 0)

          # Online if either the router or the internet answers.
          if ping -c 2 -W 3 ${router} >/dev/null || ping -c 2 -W 3 1.1.1.1 >/dev/null; then
            if [ "$fails" -gt 0 ]; then
              # Report now that we can. If sending fails, keep the state and retry next minute.
              actions=$(cat "$state/actions" 2>/dev/null || echo "none, it recovered by itself")
              /run/current-system/sw/bin/ntfy-send \
                "Wi-Fi recovered on node-1" \
                "Down for about $fails min. Actions: $actions" || exit 0
            fi
            rm -f "$state/fails" "$state/actions"
            exit 0
          fi

          fails=$((fails + 1))
          echo "$fails" > "$state/fails"
          echo "No answer from ${router} or 1.1.1.1 for $fails min"

          # Escalate: restart iwd, then reload the driver, then reboot (and again every hour).
          if [ "$fails" -eq 3 ]; then
            echo "restarted iwd at $(date +%H:%M);" >> "$state/actions"
            systemctl restart iwd || true
          elif [ "$fails" -eq 6 ]; then
            echo "reloaded the Wi-Fi driver at $(date +%H:%M);" >> "$state/actions"
            modprobe -r rtw88_8821ce || true
            sleep 2
            modprobe rtw88_8821ce || true
          elif [ "$fails" -eq 10 ] || [ $((fails % 60)) -eq 0 ]; then
            echo "rebooted at $(date +%H:%M);" >> "$state/actions"
            sync
            systemctl reboot
          fi
        '';
      };
    in
    {
      systemd.services.wifi-watchdog = {
        description = "Restart Wi-Fi, then reboot, when the network is gone";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${watchdog}/bin/wifi-watchdog";
          StateDirectory = "wifi-watchdog"; # /var/lib/wifi-watchdog, survives reboots
        };
        onFailure = [ "notify@%n.service" ]; # a bug in the script itself
      };

      systemd.timers.wifi-watchdog = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min"; # give the Wi-Fi time to come up after boot
          OnUnitActiveSec = "1min";
        };
      };
    };
}
