{ ... }:
{
  flake.modules.homeManager.base = {
    home.username = "smores";
    home.homeDirectory = "/var/home/smores";
    home.stateVersion = "26.05";
    # A live-edited program file must not stop the whole activation.
    home.backupFileExtension = "hm-bak";
    home.overwriteBackup = true;
    programs.home-manager.enable = true;
    # The user's own bash/zsh rc files stay theirs; only fish is managed.
    home.shell.enableBashIntegration = false;
    home.shell.enableZshIntegration = false;
    home.shell.enableFishIntegration = false;
  };
}
