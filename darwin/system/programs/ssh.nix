{ pkgs, username, ... }:
let
  # ssh-agent with Secure Enclave keys whose Touch ID prompt names the app and
  # command asking, see darwin/packages/enclave-agent. .install.sh creates the keys.
  enclave-agent = pkgs.callPackage ../../packages/enclave-agent { };
  home = "/Users/${username}";
  socket = "${home}/.ssh/enclave-agent.sock";
  keys = "${home}/.ssh/enclave";
in
{
  environment.systemPackages = [ enclave-agent ];

  launchd.user.agents.enclave-agent.serviceConfig = {
    ProgramArguments = [
      "${enclave-agent}/bin/enclave-agent"
      "agent"
      socket
    ];
    RunAtLoad = true;
    KeepAlive = true;
    StandardErrorPath = "${home}/Library/Logs/enclave-agent.log";
  };

  home-manager.users.${username} =
    { config, ... }:
    {
      home = {
        # For ssh-add and ssh-keygen -Y; ssh itself uses IdentityAgent below
        sessionVariables.SSH_AUTH_SOCK = socket;

        # gcloud compute ssh always passes -i ~/.ssh/google_compute_engine; ssh then
        # takes the public half and signs through the agent
        file.".ssh/google_compute_engine".text = ''
          # Placeholder so gcloud uses the enclave-agent key in google_compute_engine.pub
        '';
        file.".ssh/google_compute_engine.pub".source =
          config.lib.file.mkOutOfStoreSymlink "${keys}/ssh.pub";
      };

      # Configure SSH to include secret_config
      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        includes = [
          "~/.ssh/secret_config"
        ];

        # Suppress post-quantum KEX warning for router (doesn't support it)
        extraConfig = ''
          Host 192.168.8.1
            LogLevel ERROR
        '';

        settings = {
          # Touch ID gated key for everything else
          "*" = {
            IdentityAgent = socket;
            IdentityFile = "${keys}/ssh.pub";
            IdentitiesOnly = true;
          };

          # Use specific key for GitHub (no biometric prompts)
          "github.com" = {
            HostName = "github.com";
            IdentityFile = "${keys}/github.pub";
          };
        };
      };
    };
}
