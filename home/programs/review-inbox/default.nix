# review-inbox: pull-based PR reviews. Polls Slack for review requests
# and "fixes addressed" follow-ups (PRs not sent via Slack are ignored), and keeps one Claude conversation per
# PR (tmux window and session `review-<id>`, or a conversation already
# reviewing it, such as one the user started) running /prepare-review-g,
# so drafted reviews wait in `workmux dashboard` for /submit-review-g.
#
# Each source is a separate command printing <prId> TAB <prUrl> TAB
# <slackLink> TAB <kind> TAB <eventKey> (see inbox.sh); add a source by
# packaging a script under sources/ and listing it in `sources` below.
{ config, pkgs, lib, ... }:
let
  cfg = config.programs.review-inbox;
  inherit (lib) mkOption types;

  # Shared helpers prepended to a script: ../lib/ado.sh (ADO calls, shared
  # with the other dashboards) and ado.sh (the handled-by-someone-else
  # rule) for every command and source, and
  # claude-sessions.sh (finding PR conversations) for the two commands.
  withLibs = libs: file: lib.concatMapStrings (l: builtins.readFile l + "\n") libs + builtins.readFile file;

  source = name: inputs: env: pkgs.writeShellApplication {
    name = "review-inbox-source-${name}";
    runtimeInputs = inputs;
    runtimeEnv = env;
    # Sources read tokens from ~/.secrets at runtime.
    excludeShellChecks = [ "SC1090" ];
    text = withLibs [ ../lib/ado.sh ./ado.sh ] ./sources/${name}.sh;
  };

  # A login shell's PATH. launchd's lacks ~/.local/bin, where the native
  # installer puts claude, so the agent and the review windows get this one
  # (not the script's own PATH, which leads with its Nix runtime inputs).
  userPath = lib.concatStringsSep ":" (
    map (lib.replaceStrings [ "$HOME" ] [ config.home.homeDirectory ]) config.home.sessionPath
    ++ [
      "/etc/profiles/per-user/${config.home.username}/bin"
      "/run/current-system/sw/bin"
      "/nix/var/nix/profiles/default/bin"
      "/usr/bin" "/bin" "/usr/sbin" "/sbin"
    ]
  );

  label = "org.nix-community.home.review-inbox";

  sources = {
    slack = source "slack" (with pkgs; [ coreutils curl findutils gawk jq ]) {
      REVIEW_INBOX_SKIP_REVIEWED_BY = lib.concatStringsSep "\n" cfg.skipReviewedBy;
      REVIEW_INBOX_ADO_ORG = cfg.ado.organization;
      REVIEW_INBOX_MAX_AGE_DAYS = toString cfg.maxAgeDays;
    };
    slack-channels = source "slack-channels" (with pkgs; [ coreutils curl gawk jq ]) {
      REVIEW_INBOX_SKIP_REVIEWED_BY = lib.concatStringsSep "\n" cfg.skipReviewedBy;
      REVIEW_INBOX_ADO_ORG = cfg.ado.organization;
      REVIEW_INBOX_MAX_AGE_DAYS = toString cfg.maxAgeDays;
      REVIEW_INBOX_SLACK_CHANNELS = lib.concatStringsSep "\n" cfg.channels.names;
      REVIEW_INBOX_REQUIRED_TEAM = cfg.channels.requiredTeam;
    };
    slack-threads = source "slack-threads" (with pkgs; [ coreutils curl gawk jq ]) {
      REVIEW_INBOX_ADO_ORG = cfg.ado.organization;
      REVIEW_INBOX_FOLLOW_UP_DAYS = toString cfg.followUpDays;
    };
  };

  inbox = pkgs.writeShellApplication {
    name = "review-inbox";
    runtimeInputs = with pkgs; [ coreutils curl findutils gawk gnugrep gnused jq config.programs.tmux.package ];
    runtimeEnv = {
      REVIEW_INBOX_SOURCES = lib.concatStringsSep "\n"
        (lib.mapAttrsToList (name: pkg: "${name}=${lib.getExe pkg}") sources);
      REVIEW_INBOX_REPO = cfg.repoPath;
      REVIEW_INBOX_SESSION = cfg.tmuxSession;
      REVIEW_INBOX_MAX_OPEN = toString cfg.maxOpen;
      REVIEW_INBOX_WINDOW_PATH = userPath;
      REVIEW_INBOX_LABEL = label;
      REVIEW_INBOX_ADO_ORG = cfg.ado.organization;
      REVIEW_INBOX_FOLLOW_UP_DAYS = toString cfg.followUpDays;
      REVIEW_INBOX_SKIP_REVIEWED_BY = lib.concatStringsSep "\n" cfg.skipReviewedBy;
    };
    # inbox.sh sources ~/.secrets for the ADO token (closing finished PRs).
    excludeShellChecks = [ "SC1090" ];
    text = withLibs [ ../lib/ado.sh ./ado.sh ./claude-sessions.sh ] ./inbox.sh;
  };
  history = pkgs.writeShellApplication {
    name = "review-inbox-history";
    runtimeInputs = with pkgs; [ coreutils curl findutils fzf gawk gnugrep gnused jq config.programs.tmux.package ];
    runtimeEnv = {
      REVIEW_INBOX_BIN = lib.getExe inbox;
      REVIEW_INBOX_ADO_ORG = cfg.ado.organization;
      REVIEW_INBOX_ADO_PROJECT = cfg.ado.project;
      REVIEW_INBOX_INTERVAL = toString cfg.interval;
      REVIEW_INBOX_LABEL = label;
      REVIEW_INBOX_MAX_OPEN = toString cfg.maxOpen;
      REVIEW_INBOX_SESSION = cfg.tmuxSession;
      REVIEW_INBOX_REPO = cfg.repoPath;
      REVIEW_INBOX_FOLLOW_UP_DAYS = toString cfg.followUpDays;
      REVIEW_INBOX_SKIP_REVIEWED_BY = lib.concatStringsSep "\n" cfg.skipReviewedBy;
    };
    # history.sh sources ~/.secrets for the ADO token.
    excludeShellChecks = [ "SC1090" ];
    text = withLibs [ ../lib/ado.sh ../lib/fzf-dashboard.sh ./ado.sh ./claude-sessions.sh ] ./history.sh;
  };
in
{
  options.programs.review-inbox = {
    enable = lib.mkEnableOption "review-inbox, which opens review agents for incoming PR review requests";

    repoPath = mkOption {
      type = types.str;
      default = "/Volumes/Development/dev.azure.com/fundguard/fgrepo.git/develop";
      description = "Checkout the review agents run in. Reviews read the PR via git show, so any checkout of the repository works.";
    };

    ado = {
      organization = mkOption { type = types.str; default = "FundGuard"; };
      project = mkOption { type = types.str; default = "FundGuard"; };
    };

    channels = {
      names = mkOption {
        type = types.listOf types.str;
        default = [ "help-cinfra" "team-cinfra" "team-carbon" "full-stack" ];
        description = "Slack channels whose PR posts count as review requests when the PR requires `requiredTeam`.";
      };
      requiredTeam = mkOption {
        type = types.str;
        default = "Reviewers - CInfra";
        description = "ADO reviewer group a channel-posted PR must require to be reviewed.";
      };
    };

    skipReviewedBy = mkOption {
      type = types.listOf types.str;
      default = [ "Gilad Dayagi" ];
      description = "ADO display names whose vote, comment or merge makes a PR theirs to finish, unless you already voted or commented on it: it isn't reviewed or listed in the history TUI, and its review window is closed (the conversation is kept).";
    };

    maxAgeDays = mkOption {
      type = types.ints.positive;
      default = 3;
      description = "Look back this many days for Slack review requests, so the first poll doesn't open the whole backlog. Counted from each source's last successful poll, so requests sent while no poll ran are still picked up (gaps up to 30 days).";
    };

    followUpDays = mkOption {
      type = types.ints.positive;
      default = 14;
      description = "Watch review threads this many days back for the author's follow-up replies, counted from the source's last successful poll.";
    };

    maxOpen = mkOption {
      type = types.ints.positive;
      default = 3;
      description = "Most conversations reviewing at once (running a review step, not waiting for your triage); further requests wait until one finishes.";
    };

    interval = mkOption {
      type = types.ints.positive;
      default = 600;
      description = "Seconds between scheduled polls (launchd, macOS).";
    };

    tmuxSession = mkOption {
      type = types.str;
      default = "reviews";
      description = "tmux session that holds the review windows.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      home.packages = [ inbox history ];
      # A finished review starts the next queued one without waiting for
      # the next scheduled poll.
      programs.claude-code.settings.hooks.Stop = [
        { hooks = [ { type = "command"; command = "${lib.getExe inbox} stopped"; } ]; }
      ];
      programs.tmux.extraConfig = ''
        # --- review-inbox ---
        bind v display-popup -E -w 90% -h 80% "review-inbox history"
        # Reviews waiting for you (the list's ▶ rows); status-right shows it.
        set -g @review_inbox_status "#(${lib.getExe history} status)"
        # Clicking it opens the list; any other status click keeps the
        # default (select the clicked window).
        bind -n MouseDown1Status if -F "#{==:#{mouse_status_range},reviews}" \
          'display-popup -E -w 90% -h 80% "review-inbox history"' "switch-client -t ="
      '';
    }

    # A poll without a running tmux server does nothing, so windows don't
    # pile up while no terminal is open. TMUX_TMPDIR pins the socket
    # directory so the agent reaches the same server as the terminal.
    (lib.mkIf pkgs.stdenv.isDarwin {
      launchd.agents.review-inbox = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe inbox) "poll" ];
          StartInterval = cfg.interval;
          # Without it the first poll waits a full interval after login or switch.
          RunAtLoad = true;
          EnvironmentVariables = {
            TMUX_TMPDIR = "/private/tmp";
            PATH = userPath;
          };
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/review-inbox.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/review-inbox.log";
        };
      };
    })
  ]);
}
