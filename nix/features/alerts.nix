{
  flake.nixosModules.alerts =
    { config, pkgs, ... }:
    let
      host = config.networking.hostName;

      # ntfy-send "title" "message": posts to my ntfy.sh topic
      ntfy-send = pkgs.writeShellApplication {
        name = "ntfy-send";
        runtimeInputs = [ pkgs.curl ];
        text = ''
          curl -sS --max-time 20 --retry 5 --retry-all-errors \
            -H "Authorization: Bearer $(cat ${config.sops.secrets.ntfy-token.path})" \
            -H "Title: $1" \
            -H "Priority: high" \
            -H "Tags: rotating_light" \
            --data-binary "$2" \
            "https://ntfy.sh/$(cat ${config.sops.secrets.ntfy-topic.path})"
        '';
      };

      # Called by comin after every build and deployment ; alerts only on failure.
      comin-alert = pkgs.writeShellScript "comin-alert" ''
        [ "$COMIN_STATUS" = failed ] || exit 0
        ${ntfy-send}/bin/ntfy-send \
          "comin $COMIN_PHASE failed on $COMIN_HOSTNAME" \
          "''${COMIN_GIT_SHA:0:7}: $COMIN_ERROR_MSG"
      '';
    in
    {
      sops.secrets.ntfy-topic = { };
      sops.secrets.ntfy-token = { };

      environment.systemPackages = [ ntfy-send ]; # for manual tests

      # notify@<unit>.service: add onFailure = [ "notify@%n.service" ] to any unit.
      systemd.services."notify@" = {
        description = "Alert that %I failed";
        serviceConfig.Type = "oneshot";
        scriptArgs = "%I";
        script = ''
          ${ntfy-send}/bin/ntfy-send "$1 failed on ${host}" \
            "$(${pkgs.systemd}/bin/journalctl -u "$1" -n 15 --no-pager -o cat)"
        '';
      };

      services.comin.postBuildCommand = comin-alert;
      services.comin.postDeploymentCommand = comin-alert;
      systemd.services.incus-preseed.onFailure = [
        "notify@%n.service"
      ];
    };
}
