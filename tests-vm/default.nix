# NixOS VM Integration Tests index
{
  pkgs,
  self,
  inputs,
}: let
  runTest = testFile:
    pkgs.testers.runNixOSTest (
      let
        test = import testFile {inherit pkgs self inputs;};
      in
        test
        // {
          defaults =
            (test.defaults or {})
            // {
              _module.args = {
                inherit inputs;
                inherit (inputs) self;
              };
            };
        }
    );
in {
  boot-fallback = runTest ./boot-fallback.nix;
  caddy-proxy = runTest ./caddy-proxy.nix;
  emergency-access = runTest ./emergency-access.nix;
  loki-ruler = runTest ./loki-ruler.nix;
  zfs-backup = runTest ./zfs-backup.nix;
  zfs-boot = runTest ./zfs-boot.nix;
  streaming-services = runTest ./streaming-services.nix;
  airplay-mirror = runTest ./airplay-mirror.nix;
  deferred-maintenance = runTest ./deferred-maintenance.nix;
  monitoring-alerting = runTest ./monitoring-alerting.nix;
}
