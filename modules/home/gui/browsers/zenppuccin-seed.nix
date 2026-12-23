# Seed real Zenppuccin theme files into a Zen profile.
#
# Kept as its own derivation so the idempotence check in flake-parts/dev.nix
# builds the same script the default-profile activation and the kiosk
# ExecStartPre run.
{
  lib,
  writeShellApplication,
  coreutils,
  findutils,
  # Profile path relative to $HOME.
  profile,
  # Directory holding every path listed in cssFiles.
  theme,
  # CSS paths installed under chrome/zenppuccin; anything else there is pruned.
  cssFiles,
  # Generated top-level chrome/userChrome.css and chrome/userContent.css.
  userChrome,
  userContent,
}: let
  q = lib.escapeShellArg;
  known = lib.concatStringsSep " " cssFiles;
in
  writeShellApplication {
    name = "zenppuccin-profile-seed";
    runtimeInputs = [coreutils findutils];
    text = ''
      profile="$HOME/${profile}"
      chrome="$profile/chrome"
      known=${q known}
      mkdir -p "$chrome/zenppuccin"

      # Drop stale files and symlinked directories before seeding so the theme
      # directory tracks cssFiles exactly and install writes only below it.
      while IFS= read -r rel; do
        rel="''${rel#./}"
        case " $known " in
          *" $rel "*) ;;
          *)
            rm -rf "$chrome/zenppuccin/$rel"
            ;;
        esac
      done < <(cd "$chrome/zenppuccin" && find . \( -type f -o -type l \) -print)
      find "$chrome/zenppuccin" -mindepth 1 -type d -empty -delete

      # Replace symlinks (Home Manager links store paths, which about: pages
      # cannot follow out of the profile) and leave identical regular files
      # untouched so reruns are a no-op.
      seed_file() {
        src="$1"
        dest="$2"
        if [ -L "$dest" ] || [ ! -f "$dest" ] || ! cmp -s "$src" "$dest"; then
          rm -f "$dest"
          install -D -m 0644 "$src" "$dest"
        fi
      }

      ${lib.concatMapStrings (rel: ''
          seed_file ${q "${theme}/${rel}"} "$chrome/zenppuccin/${rel}"
        '')
        cssFiles}

      seed_file ${q (toString userChrome)} "$chrome/userChrome.css"
      seed_file ${q (toString userContent)} "$chrome/userContent.css"
    '';
  }
