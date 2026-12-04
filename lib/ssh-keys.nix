# Public SSH keys authorized for the fleet user on every host, NixOS and the
# nix-on-droid phone alike. Private halves live in sops; only public keys
# belong here, so the phone's sshd can consume the same list the NixOS users
# module grants.
{
  authorizedKeys = [
    # m920q and the other NixOS hosts (sops secret private/id_ed25519).
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILb6i2hFXxCZFLxxkDHKzyoyNO7pZjH4B177Ia+zZuJw fel.schausberger@gmail.com"
  ];
}
