{
  pkgs,
  lib,
  ...
}: {
  home.packages = with pkgs; [
    bash-completion
  ];

  programs.bash = {
    enable = true;
    package = pkgs.bashInteractive;

    # Shell aliases
    shellAliases = {
      ll = "ls -l";
      la = "ls -la";
      grep = "grep --color=auto";
      ".." = "cd ..";
      "..." = "cd ../..";
    };

    # History configuration
    historyControl = ["ignoredups" "ignorespace"];
    historyIgnore = ["ls" "cd" "exit"];
    historySize = 10000;
    historyFileSize = 20000;

    # Bash-specific initialization
    bashrcExtra = ''
      # Enable bash completion
      if [ -f ${pkgs.bash-completion}/etc/profile.d/bash_completion.sh ]; then
        source ${pkgs.bash-completion}/etc/profile.d/bash_completion.sh
      fi

      # Custom functions
      mkcd() {
        mkdir -p "$1" && cd "$1"
      }

      extract() {
        if [ -f "$1" ]; then
          case "$1" in
            *.tar.bz2)   tar xjf "$1"    ;;
            *.tar.gz)    tar xzf "$1"    ;;
            *.bz2)       bunzip2 "$1"    ;;
            *.rar)       unrar x "$1"    ;;
            *.gz)        gunzip "$1"     ;;
            *.tar)       tar xf "$1"     ;;
            *.tbz2)      tar xjf "$1"    ;;
            *.tgz)       tar xzf "$1"    ;;
            *.zip)       unzip "$1"      ;;
            *.Z)         uncompress "$1" ;;
            *.7z)        7z x "$1"       ;;
            *)           echo "'$1' cannot be extracted via extract()" ;;
          esac
        else
          echo "'$1' is not a valid file"
        fi
      }

      # Better directory navigation
      shopt -s autocd 2>/dev/null || true        # Change to directory by typing name
      shopt -s cdspell 2>/dev/null || true       # Autocorrect typos in path names
      shopt -s dirspell 2>/dev/null || true      # Autocorrect typos in directory names
      shopt -s checkwinsize 2>/dev/null || true  # Check window size after each command
      shopt -s histappend 2>/dev/null || true    # Append to history file, don't overwrite

      # Enable programmable completion
      shopt -s progcomp 2>/dev/null || true

      # Emergency shell functions - NixOS integrated
      ${(import ./emergency-functions.nix {inherit lib;}).emergencyShellFunctions.bash}

      # Smart rm function - safe by default with clear messaging
      rm() {
        local force_mode=false
        local filtered_args=()

        # Parse arguments for force flags
        for arg in "$@"; do
          if [[ "$arg" == "-f" || "$arg" == "--force" ]]; then
            force_mode=true
          else
            filtered_args+=("$arg")
          fi
        done

        # Check if we're in an interactive shell and not in a script context
        local is_interactive=false
        if [[ $- == *i* ]] && [[ -z "$BASH_EXECUTION_STRING" ]]; then
          is_interactive=true
        fi

        if [[ "$force_mode" == true ]]; then
          # Force mode: use real rm
          if [[ "$is_interactive" == true ]]; then
            echo "Using force delete (real rm)"
          fi
          command rm "$@"
        elif [[ "$is_interactive" == true ]]; then
          # Interactive mode: use safe rip with message
          echo "Using safe delete (rip) - files moved to graveyard"
          echo "   Use 'rm -f' for permanent deletion"
          # Graveyard comes from RIP_GRAVEYARD (safe-rm.nix); an explicit
          # --graveyard here overrode it with a stale /per/home path and let
          # the graveyard grow unbounded on the wrong dataset (98G on m920q,
          # 2026-09 disk-full incident).
          rip "''${filtered_args[@]}"
        else
          # Script mode: use real rm silently to avoid breaking automation
          command rm "$@"
        fi
      }

      # Emergency mode detection using shared function
      if __emergency_check; then
        echo "Emergency shell mode active - staying in bash"
        echo "   Type 'emergency-help' for recovery options"
        echo "   Type 'emergency-off' to disable emergency mode"
        PS1='[EMERGENCY] \u@\h:\w\$ '
      else
        # IRIS is a TUI that spawns the shell it drives itself, so the
        # readline hooks have to come from the rc of that fresh bash. Only the
        # shell IRIS launched (IRIS_PID is its parent) gets them; the
        # autostart branch inside `iris init bash` stays inert because
        # IRIS_PID is set, so a bash IRIS did not launch never wraps itself.
        # A nested bash or a multiplexer pane inherits these variables but is
        # not driven by that IRIS instance, so the PPID check keeps it from
        # writing into the outer session's fd.
        if [ -n "$IRIS_PID" ] && [ -n "$IRIS_FD" ] && [ "$IRIS_PID" = "$PPID" ] &&
          command -v iris >/dev/null 2>&1; then
          eval "$(iris init bash)"
        fi

        # Interactive shell transition. .bashrc is also sourced by
        # non-interactive login shells (scripts, stdin, activation), so the
        # guard checks $- for the interactive flag instead of relying on
        # BASH_EXECUTION_STRING, which only covers `bash -c`. The execution
        # string check still keeps `bash -ic` from replacing its command.
        # A systemd service's own shell skips the transition; a terminal that
        # the service launches does not. Rex terminals inherit the server's
        # SYSTEMD_EXEC_PID but are a different process, so they start fish like
        # any other interactive login. Home Manager activation is excluded by
        # the $0 check.
        # IRIS: its child shell must stay bash (IRIS drives bash, not fish), and
        # IRIS_RESCUE marks the plain shell IRIS falls back to on config errors.
        if [[ $- == *i* &&
              -z ''${BASH_EXECUTION_STRING} &&
              $(${pkgs.procps}/bin/ps --no-header --pid=$PPID --format=comm 2>/dev/null || echo "unknown") != "fish" &&
              "''${SYSTEMD_EXEC_PID:-}" != "$$" &&
              -z "$IRIS_PID" &&
              -z "$IRIS_RESCUE" &&
              "$0" != *"hm-setup-env"* ]]; then
          # One bounded start of the exact binary that replaces this shell.
          # The probe runs fish non-interactively, so it proves the binary and
          # the non-interactive configuration start; interactive init is not
          # exercised. A failed probe stays in bash, the emergency shell.
          __fish_bin=${pkgs.fish}/bin/fish
          if [[ -x $__fish_bin ]] &&
            ${pkgs.coreutils}/bin/timeout 5s "$__fish_bin" -c 'exit 0' &> /dev/null; then
            if shopt -q login_shell; then
              exec "$__fish_bin" --login
            else
              exec "$__fish_bin"
            fi
          else
            echo "fish failed to start - staying in bash" >&2
            echo "   Try: fish --no-config" >&2
            PS1='\u@\h:\w\$ '
          fi
        else
          PS1='\u@\h:\w\$ '
        fi
      fi
    '';

    # Profile initialization (runs for login shells)
    profileExtra = ''
      # Add local bin to PATH if it exists
      if [ -d "$HOME/.local/bin" ]; then
        PATH="$HOME/.local/bin:$PATH"
      fi
    '';
  };
}
