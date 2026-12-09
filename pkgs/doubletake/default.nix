{
  lib,
  buildGoModule,
  fetchFromGitHub,
  pkg-config,
  makeWrapper,
  gst_all_1,
  pipewire,
  pulseaudio,
}:
buildGoModule rec {
  pname = "doubletake";
  version = "0.7.0";
  rev = "3c768321b21e56b6a2581a498f1be56a98670e4d";

  src = fetchFromGitHub {
    owner = "omarroth";
    repo = "doubletake";
    rev = "v${version}";
    hash = "sha256-X2fQQxiel4IYOGaRNG0cS6XwXAzZkJ72tu0q6hlHVhU=";
  };

  vendorHash = "sha256-XOUpy/2uNOSMgAmxc7ZcjXWKn90Owswm+buAoZSaE54=";

  # The GStreamer capture and ALAC paths use cgo; the native backend would
  # only support audio on Linux and cannot play files or mirror a desktop.
  env.CGO_ENABLED = "1";

  subPackages = ["cmd/doubletake"];

  nativeBuildInputs = [
    pkg-config
    makeWrapper
  ];

  buildInputs = [
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  ldflags = [
    "-X doubletake/internal/version.Version=${version}"
    "-X doubletake/internal/version.Commit=${rev}"
  ];

  # The binary loads plugins at runtime; GStreamer does not search the Nix
  # store. gst-vaapi was folded into gst-plugins-bad in GStreamer 1.28, and
  # PipeWire's screencast source ships in the pipewire package.
  postInstall = ''
    for bin in $out/bin/*; do
      wrapProgram "$bin" \
        --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "${lib.makeSearchPath "lib/gstreamer-1.0" [
      gst_all_1.gstreamer.out
      gst_all_1.gst-plugins-base
      gst_all_1.gst-plugins-good
      gst_all_1.gst-plugins-bad
      gst_all_1.gst-plugins-ugly
      gst_all_1.gst-libav
      pipewire
    ]}" \
        --prefix PATH : "${lib.makeBinPath [
      gst_all_1.gstreamer
      pipewire
      pulseaudio
    ]}"
    done
  '';

  meta = with lib; {
    description = "AirPlay screen mirroring sender for Linux";
    homepage = "https://github.com/omarroth/doubletake";
    license = licenses.gpl3Only;
    maintainers = [];
    platforms = platforms.linux;
    mainProgram = "doubletake";
  };
}
