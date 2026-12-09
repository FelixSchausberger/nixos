{
  writeShellApplication,
  uxplay,
  doubletake,
  coreutils,
  gnugrep,
  iproute2,
  systemd,
}:
writeShellApplication {
  name = "airplay-harness";

  runtimeInputs = [
    uxplay
    doubletake
    coreutils
    gnugrep
    iproute2
    systemd
  ];

  text = ''
    # Mirror a synthetic A/V stream into a private UxPlay instance with
    # fakesink sinks, so the receiver's pairing, decrypt and GStreamer
    # pipelines can be exercised without a Mac client, a display, or the
    # projector. Production's waylandsink/kmssink and HDMI routing stay
    # covered by streaming-services and the module's eval assertions.
    port=47000
    rtsp=$((port + 1))
    duration="''${DURATION:-20}"
    uxplay_bin="''${UXPLAY:-${uxplay}/bin/uxplay}"
    doubletake_bin="''${DOUBLETAKE:-${doubletake}/bin/doubletake}"

    if ! systemctl is-active --quiet avahi-daemon.service; then
      echo "airplay-harness: avahi-daemon.service must be running for UxPlay registration" >&2
      exit 1
    fi

    if ss -ltn | grep -q ":$rtsp "; then
      echo "airplay-harness: port $rtsp is already in use; stop the conflicting UxPlay instance" >&2
      exit 1
    fi

    tmp=$(mktemp -d "''${TMPDIR:-/tmp}/airplay-harness.XXXXXX")
    uxpid=
    cleanup() {
      if [ -n "$uxpid" ]; then
        kill "$uxpid" 2>/dev/null || true
        wait "$uxpid" 2>/dev/null || true
      fi
    }
    trap cleanup EXIT

    # Isolate saved pairings so each run exercises pair-setup instead of
    # whichever receiver credentials an earlier run left behind.
    export XDG_CONFIG_HOME="$tmp/config"
    mkdir -p "$XDG_CONFIG_HOME"

    stdbuf -oL "$uxplay_bin" \
      -n AirPlayHarness -nh -vsync no -vs fakesink -as fakesink -p "$port" \
      >"$tmp/uxplay.log" 2>&1 &
    uxpid=$!

    for _ in $(seq 1 20); do
      if ss -ltn | grep -q ":$rtsp "; then
        break
      fi
      sleep 0.5
    done
    if ! ss -ltn | grep -q ":$rtsp "; then
      echo "airplay-harness: UxPlay did not listen on $rtsp" >&2
      cat "$tmp/uxplay.log" >&2
      exit 1
    fi

    rc=0
    timeout --signal=TERM --kill-after=5 "$duration" "$doubletake_bin" \
      -target 127.0.0.1 -port "$rtsp" -test -hwaccel none -debug \
      >"$tmp/doubletake.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
      echo "airplay-harness: doubletake exited with $rc" >&2
      cat "$tmp/doubletake.log" >&2
      exit 1
    fi

    kill "$uxpid" 2>/dev/null || true
    wait "$uxpid" 2>/dev/null || true
    uxpid=

    failed=0
    require_log() {
      log=$1
      pattern=$2
      if ! grep -q "$pattern" "$log"; then
        echo "airplay-harness: missing '$pattern' in $log" >&2
        failed=1
      fi
    }
    reject_log() {
      log=$1
      pattern=$2
      if grep -q "$pattern" "$log"; then
        echo "airplay-harness: unexpected '$pattern' in $log" >&2
        failed=1
      fi
    }

    require_log "$tmp/doubletake.log" "pairing complete"
    require_log "$tmp/doubletake.log" "mirror session ready"
    require_log "$tmp/doubletake.log" "audio capture started"
    require_log "$tmp/uxplay.log" "Client identified as User-Agent"
    require_log "$tmp/uxplay.log" "Begin streaming to GStreamer video pipeline"
    require_log "$tmp/uxplay.log" "start audio connection"
    reject_log "$tmp/uxplay.log" "decryption of video packet failed"

    if [ "$failed" -ne 0 ]; then
      echo "--- doubletake log ---" >&2
      cat "$tmp/doubletake.log" >&2
      echo "--- uxplay log ---" >&2
      cat "$tmp/uxplay.log" >&2
      exit 1
    fi

    echo "airplay-harness: mirror OK for ''${duration}s (video and audio, no decrypt errors)"
  '';
}
