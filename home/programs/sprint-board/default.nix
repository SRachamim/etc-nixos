# sprint-board: an fzf TUI over my work items in the team's current ADO
# sprint (tmux prefix b). It refreshes while open; while closed, its tmux
# status segment (the ▶ count) refreshes stale rows, so no launchd poller.
# Built on the dashboard frame shared with review-inbox's history (../lib).
{ config, pkgs, lib, ... }:
let
  cfg = config.programs.sprint-board;
  inherit (lib) mkOption types;

  withLibs = libs: file: lib.concatMapStrings (l: builtins.readFile l + "\n") libs + builtins.readFile file;

  board = pkgs.writeShellApplication {
    name = "sprint-board";
    runtimeInputs = with pkgs; [ coreutils curl findutils fzf gawk git jq config.programs.tmux.package ];
    runtimeEnv = {
      SPRINT_BOARD_ADO_ORG = cfg.ado.organization;
      SPRINT_BOARD_ADO_PROJECT = cfg.ado.project;
      SPRINT_BOARD_TEAM = cfg.team;
      SPRINT_BOARD_REPO = cfg.repoPath;
      SPRINT_BOARD_BUILD = cfg.buildPipeline;
      SPRINT_BOARD_STATUS_REFRESH = toString cfg.statusRefresh;
      SPRINT_BOARD_STATE_ORDER = lib.concatStringsSep "\n" cfg.stateOrder;
    };
    # ../lib/ado.sh sources ~/.secrets for the ADO token.
    excludeShellChecks = [ "SC1090" ];
    text = withLibs [ ../lib/ado.sh ../lib/fzf-dashboard.sh ] ./board.sh;
  };
in
{
  options.programs.sprint-board = {
    enable = lib.mkEnableOption "sprint-board, a TUI over your work items in the current ADO sprint";

    ado = {
      organization = mkOption { type = types.str; default = "FundGuard"; };
      project = mkOption { type = types.str; default = "FundGuard"; };
    };

    team = mkOption {
      type = types.str;
      default = "Carbon";
      description = "ADO team whose current iteration (@CurrentIteration) the board lists.";
    };

    stateOrder = mkOption {
      type = types.listOf types.str;
      default = [ "New" "ReOpened" "Active" "Code Review" "Stabilizing" "Triaged" "Blocked" "To Remove Suppression" "Resolved" "Deployed" "Closed" ];
      description = "Row order by state, in the order work flows; states not listed follow, by category (proposed, in progress, resolved, completed). Within a state, rows go by priority, then oldest first.";
    };

    statusRefresh = mkOption {
      type = types.ints.positive;
      default = 600;
      description = "Seconds after which the tmux status segment rebuilds the board's rows in the background, so its count stays current while the board is closed (only while a tmux server runs).";
    };

    buildPipeline = mkOption {
      type = types.str;
      default = "gated-common";
      description = "Pipeline whose latest run on an active PR's merge ref the board shows as its build.";
    };

    repoPath = mkOption {
      type = types.str;
      default = "/Volumes/Development/dev.azure.com/fundguard/fgrepo.git/develop";
      description = "Checkout an agent started from the board (key a) runs in; its skill creates the item's worktree from there.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ board ];
    programs.tmux.extraConfig = ''
      # --- sprint-board ---
      bind b display-popup -E -w 90% -h 80% "sprint-board"
      # Items nothing blocks you on (the board's ▶ rows); status-right
      # shows it, and a click on it opens the board (home/shared.nix).
      set -g @sprint_board_status "#(${lib.getExe board} status)"
    '';
  };
}
