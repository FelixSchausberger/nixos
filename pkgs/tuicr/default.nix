# nixpkgs ships tuicr 0.30.0. 0.31.0 identifies jj commits by change id, so
# review comments stay anchored when a worker amends its change (upstream
# #1059); the worker review follow-up loop depends on that. Remove this pin
# once nixpkgs carries 0.31.0.
{pkgs}:
pkgs.tuicr.overrideAttrs (prev: rec {
  version = "0.31.0";

  src = pkgs.fetchFromGitHub {
    owner = "agavra";
    repo = "tuicr";
    tag = "v${version}";
    hash = "sha256-zz5Zk9anj0OcHkb/HDcBR6kn2HtJxanz5iksJiRRke4=";
  };

  cargoHash = "sha256-iX3Tx+/HgkuVNfvs0jLLDw1SI7nNTyKhF8v2uRqocD4=";

  # 0.31.0 pulls aws-lc-sys, and cargoUseSystemLibs exports
  # AWS_LC_SYS_USE_SYSTEM=1 for every Rust build; without the library the
  # crate's build script fails rather than falling back to its bundled copy.
  buildInputs = prev.buildInputs ++ [pkgs.aws-lc];
})
