{ ... }:
{
  homebrew = {
    enable = true;
    onActivation = {
      autoUpdate = true;
      cleanup = "zap";
      upgrade = true;
    };
    taps = [
      "nikitabobko/tap"
    ];
    brews = [
      "workmux"
    ];
    casks = [
      "nikitabobko/tap/aerospace"
      "finicky"
      "grok-build-app"
      "ghostty"
      "google-chrome"
      "google-drive"
      "sf-symbols"
      "signal"
    ];
  };
}
