# Bless-driven cleanup of proven-unbootable generations.
#
# systemd-boot boot counting skips entries whose tries hit +0-<tries>, but the
# generations stay in the system profile. This service runs once per boot:
# exhausted entries map (via their init= store path) to profile generation
# numbers; proven-bad, non-current generations are deleted once at least
# minGoodGenerations good ones exist (good = blessed suffixless entry on the
# ESP, or the running generation). Exhausted entry files are always removed
# immediately so they can never be selected again. Everything is reported to
# the journal and (best-effort) ntfy; the unit always exits 0 so a helper
# failure can never fail a boot.
#
# Deleting the generation is enough for its remaining entry files: the
# systemd-boot builder garbage-collects entries whose generation disappeared
# on the next bootloader install, so this service does not chase them.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.bootFallback;
in {
  options.modules.system.bootFallback = {
    enable = lib.mkEnableOption "bless-driven cleanup of proven-unbootable generations";
    ntfyUrl = lib.mkOption {
      type = lib.types.str;
      # The maintenance channel is the host's alert endpoint; defaulting here
      # instead of to a literal localhost URL kept desktop, which runs no ntfy,
      # publishing every boot-fallback alert into a closed port.
      default = config.modules.system.maintenance.monitoring.ntfyUrl or "";
      defaultText = lib.literalExpression "config.modules.system.maintenance.monitoring.ntfyUrl";
      description = "ntfy URL receiving boot-fallback alerts (best-effort; cleanup never depends on it).";
    };
    minGoodGenerations = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Delete bad generations only when at least this many good ones exist.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Blessing is a once-per-boot operation (run from boot-complete.target).
    # On a long-lived boot the running generation may have aged out of the
    # profile, so switch-to-configuration reactivations of this unit re-run
    # bless against an ESP that no longer holds its entry or boot counter
    # file; bless then exits with an error that drags the whole activation
    # down. The wrapper keeps genuine boot-complete blessings and continues
    # logging missing-entry states as warnings instead of failures (the
    # running generation is good by construction even if its entry was GC'd).
    systemd.services."systemd-bless-boot" = {
      restartIfChanged = false;
      serviceConfig.ExecStart = [
        ""
        (pkgs.writeShellScript "bless-boot-good" ''
          out=$(${pkgs.systemd}/lib/systemd/systemd-bless-boot good 2>&1) ||
            echo "$out: entry on the ESP is gone; nothing to bless (harmless on long-lived boots)" >&2
        '')
      ];
    };

    systemd.services.boot-fallback-cleanup = {
      description = "Delete generations whose boot entries exhausted boot-count tries";
      wantedBy = ["multi-user.target"];
      after = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        # Once per boot, not once per activation: switch-to-configuration
        # starts wanted-but-inactive units, so without this the cleanup reran
        # on every deploy (244 runs across 5 boots before this was added).
        RemainAfterExit = true;
      };
      # NixOS prepends `set -e` to `script` wrappers, so every pipeline with
      # an expected non-zero status (empty grep, entry without init=) must
      # be guarded with `|| true` or an `if` condition. Otherwise the common
      # case (no exhausted entries) fails the unit despite the `exit 0`s.
      script = ''
        set -uo pipefail
        PROFILE=/nix/var/nix/profiles/system
        MIN_GOOD=${toString cfg.minGoodGenerations}
        TRIES=${toString config.boot.loader.systemd-boot.bootCounting.tries}
        # config.nix.package, not pkgs.nix: nix.conf is Determinate Nix's file
        # and nixpkgs' nix warns about its settings on every startup.
        NIX_ENV=${config.nix.package}/bin/nix-env
        TAG=boot-fallback-cleanup
        # Suffix of an entry that used up its boot tries; the builder writes
        # +0-<tries> by default.
        exhausted_suffix=+0-''${TRIES}

        ${(import ../../lib/ntfy-send.nix {inherit pkgs lib;}) {
          primary = cfg.ntfyUrl;
          secondaryFile = config.modules.system.maintenance.monitoring.secondaryNtfyUrlFile or "";
        }}

        shopt -s nullglob
        current_toplevel=$(readlink -f /run/current-system)
        profile_toplevel=$(readlink -f "$PROFILE")

        # Print the profile generation number owning a toplevel store path.
        gen_of_toplevel() {
          local want=$1 link n
          for link in "$PROFILE"-*-link; do
            # A generation link is a symlink; a target the GC removed still
            # identifies the generation nix-env has to delete.
            [ -L "$link" ] || continue
            if [ "$(readlink -f "$link")" = "$want" ]; then
              n="''${link#$PROFILE-}"
              echo "''${n%-link}"
              return 0
            fi
          done
          return 1
        }

        # init= store path of an entry file (empty when none, e.g. rescue entries).
        entry_init() {
          grep -oE 'init=/nix/store/[A-Za-z0-9._-]+-nixos-system-[^ [:space:]"]*' "$1" 2>/dev/null | head -1 || true
        }

        # Good generations: blessed (suffixless) entries plus the running one
        # (which is good by construction even if its entry file was GC'd).
        good_gens=""
        for entry in /boot/loader/entries/nixos-*.conf; do
          case "$entry" in *+*-*.conf) continue ;; esac
          init=$(entry_init "$entry" || true)
          [ -n "$init" ] || continue
          g=$(gen_of_toplevel "$(dirname "''${init#init=}")") || continue
          good_gens="$good_gens $g"
        done
        if g=$(gen_of_toplevel "$current_toplevel"); then
          good_gens="$good_gens $g"
        fi
        good_count=$(echo "$good_gens" | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -nu | wc -l || true)
        good_count=$(echo "$good_count" | tr -d '[:space:]')
        [ -n "$good_count" ] || good_count=0

        # Bad generations: exhausted entries mapping to a profile gen.
        bad_gens=""
        for entry in /boot/loader/entries/nixos-*"$exhausted_suffix".conf; do
          init=$(entry_init "$entry" || true)
          if [ -z "$init" ]; then
            echo "$TAG: skip $(basename "$entry") (no init= path; likely specialisation)"
            continue
          fi
          top=$(dirname "''${init#init=}")
          if [ "$top" = "$current_toplevel" ] || [ "$top" = "$profile_toplevel" ]; then
            echo "$TAG: skip $(basename "$entry") (current generation, never delete)"
            continue
          fi
          if g=$(gen_of_toplevel "$top"); then
            bad_gens="$bad_gens $g"
          else
            echo "$TAG: skip $(basename "$entry") (toplevel not a profile generation)"
          fi
        done
        bad_gens=$(echo "$bad_gens" | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -nu | tr '\n' ' ' || true)

        if [ -z "''${bad_gens// }" ]; then
          echo "$TAG: no exhausted entries ($good_count good generations)"
          exit 0
        fi

        if [ "$good_count" -lt "$MIN_GOOD" ]; then
          msg="Keeping proven-unbootable generation(s):$bad_gens (only $good_count good, need $MIN_GOOD); remove entry files only, delete manually once stable"
          echo "$TAG: $msg"
          # Still remove the exhausted files: unselectable now, and they would
          # otherwise be attempted again before the next install.
          for entry in /boot/loader/entries/nixos-*"$exhausted_suffix".conf; do rm -f "$entry"; done
          ntfy_send "Boot fallback cleanup deferred" "high" "warning,cd" "$msg"
          exit 0
        fi

        failed=""
        ok_gens=""
        for g in $bad_gens; do
          if $NIX_ENV -p "$PROFILE" --delete-generations "$g" >/dev/null 2>&1; then
            ok_gens="$ok_gens $g"
          else
            failed="$failed $g"
          fi
        done

        # Remove the exhausted entries in every outcome: boot counting already
        # skips them, and both messages below promise they are gone.
        for entry in /boot/loader/entries/nixos-*"$exhausted_suffix".conf; do rm -f "$entry"; done

        if [ -n "''${failed// }" ]; then
          msg="nix-env --delete-generations failed for:$failed; entry files removed, delete manually"
          echo "$TAG: $msg" >&2
          ntfy_send "Boot fallback cleanup needs attention" "high" "warning,cd" "$msg"
        else
          msg="Deleted proven-unbootable generation(s):$ok_gens ($good_count good remain)"
          echo "$TAG: $msg"
          ntfy_send "Boot fallback cleanup" "default" "warning,cd" "$msg"
        fi
        exit 0
      '';
    };
  };
}
