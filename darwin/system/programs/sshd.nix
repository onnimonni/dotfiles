_: {
  # Don't let nix-darwin ssh-keygen host keys on every activation; macOS
  # creates its own when Remote Login is enabled.
  services.openssh.hostKeys = [ ];

  # Allow more auth attempts so multiple ssh keys don't exhaust MaxAuthTries
  environment.etc."ssh/sshd_config.d/99-max-auth-tries.conf" = {
    text = ''
      MaxAuthTries 10
    '';
  };
}
