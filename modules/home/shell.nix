{
  flake.modules.homeManager.shell.programs = {
    fish.enable = true;
    zoxide.enable = true;
  };
  flake.modules.homeManager.git.programs.git = {
    enable = true;
    settings.pull.rebase = true;
  };
}
