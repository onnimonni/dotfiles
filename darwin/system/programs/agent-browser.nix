# Browser automation CLI for AI agents: https://agent-browser.dev
{ pkgs, username, ... }:
{
  environment.systemPackages = [
    pkgs.agent-browser
  ];

  # Reuse Chrome from homebrew cask instead of `agent-browser install` download
  environment.variables.AGENT_BROWSER_EXECUTABLE_PATH = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

  # Discovery skill shipped with the package; points agents to `agent-browser skills get core`
  home-manager.users.${username}.home.file.".claude/skills/agent-browser".source =
    "${pkgs.agent-browser}/skills/agent-browser";
}
