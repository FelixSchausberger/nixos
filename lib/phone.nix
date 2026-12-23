# Declarative manifest for the Pixel 10a GrapheneOS migration. Every fact has
# one authoritative source here; `pixel-provision` (pkgs/pixel-provision)
# renders it into an adb-driven configure-and-install pass plus printed
# checklists for the lanes Android only offers interactively. Package
# membership is verified at plan time: the F-Droid ids against the fdroidcl
# index, the Obtainium upstreams against their GitHub release assets. This
# file is data only: a pure function returning the manifest attrset; the sole
# consumer applies it with {} (pkgs/pixel-provision).
_: {
  settings =
    # System settings applied via `adb shell settings --user <id> put
    # <namespace> <key> <value>` to every profile the manifest covers. Private
    # DNS stays off: Android's strict DoT cannot work on a Tailscale VPN
    # network, because the split tunnel has no route to the DoT servers, so the
    # resolver is left without any, the private-DNS probe fails and the network
    # never validates ("Private DNS server cannot be accessed"). The specifier
    # is cleared as well: a stale hostname is inert while the mode is off, but
    # switching the mode back on would send queries to a resolver the VPN
    # cannot reach. Instead the tailnet's sole global nameserver (admin
    # console) is AdGuard Home at 100.105.37.12, and this manifest keeps Use
    # Tailscale DNS on. A second global nameserver is deliberately not
    # configured because Tailscale races resolvers.
    # Lockdown stays off: with Tailscale as the always-on app, lockdown blocks
    # every non-VPN app while Tailscale is logged out, including the browser
    # that must load the interactive login URL. A private space inherits these
    # rows when it is created, so a lockdown value here would recreate the
    # deadlock there.
    {
      global = [
        ["private_dns_mode" "off"]
        ["private_dns_specifier" ""]
      ];
      secure = [
        ["always_on_vpn_app" "com.tailscale.ipn"]
        ["always_on_vpn_lockdown" "0"]
      ];
    };

  lanes = {
    # Verified against the official F-Droid repo index (fdroidcl show).
    # The F-Droid builds are F-Droid-signed: fresh sign-in or re-pairing
    # where the 9a held an upstream-signed build (DAVx5: same id, other key).
    fdroid = [
      "com.termux"
      "com.termux.nix" # nix-on-droid app itself; `nix-on-droid switch` rides it
      "com.termux.widget"
      "at.bitfire.davdroid"
      "at.bitfire.icsdroid"
      "net.thunderbird.android" # mailbox.org IMAP/SMTP; account added in-app
      "org.fossify.calendar"
      "org.tasks"
      "io.heckel.ntfy"
      "com.beemdevelopment.aegis"
      "com.github.catfriend1.syncthingfork" # the vault sync; verified: the index carries it, fdroidcl installs it
      "me.zhanghai.android.files" # Material Files: WebDAV client for https://files.schausberger.dev (verified: fdroidcl id)
      # Bootstrap clients the 10a bench proved necessary: fdroidcl installs
      # ids without any client, but the F-Droid client stays for browsing
      # and Aurora's anonymous session serves the whole Aurora lane.
      "org.fdroid.fdroid"
      "com.aurora.store"
    ];

    # Upstream GitHub-release APKs, imported in bulk via Obtainium's
    # `obtainium://apps/` deep link. Ids are matched against the 9a dump;
    # Obtainium's id field is bookkeeping only.
    obtainium = [
      {
        id = "app.alextran.immich";
        name = "Immich";
        author = "immich-app";
        url = "https://github.com/immich-app/immich";
      }
      {
        id = "com.nextcloud.client";
        name = "Nextcloud";
        author = "nextcloud";
        url = "https://github.com/nextcloud/android";
      }
      {
        id = "com.tailscale.ipn";
        name = "Tailscale";
        author = "tailscale";
        url = "https://github.com/tailscale/tailscale-android";
      }
      {
        id = "com.limelight";
        name = "Moonlight";
        author = "moonlight-stream";
        url = "https://github.com/moonlight-stream/moonlight-android";
      }
      {
        # GitHub-only release, so Aurora cannot track it. The release also
        # carries a root flavour and an unversioned duplicate; the filter
        # pins Obtainium to the standard versioned APK.
        id = "com.butterpollo.client";
        name = "Nightjar";
        author = "RamazanKara";
        url = "https://github.com/RamazanKara/nightjar";
        apkFilterRegEx = "^nightjar-[0-9]+\\.[0-9]+\\.[0-9]+\\.apk$";
      }
      {
        # UPM runs ReVanced, Morphe and Reseam patch bundles in one place;
        # its runtimes bundle the Morphe and Reseam engines, so the two
        # dedicated managers stay dropped. Bench-verified id: the APK's
        # applicationId (app/build.gradle.kts) governs, and Obtainium
        # matches imports against it. Pin the arm64-v8a asset in Obtainium
        # (Tensor G4; universal re-picks flavors per update).
        id = "app.universal.patch.manager";
        name = "UPM";
        author = "Jman-Github";
        url = "https://github.com/Jman-Github/Universal-Patch-Manager";
      }
      {
        id = "com.steamcontroller.android";
        name = "SteamController";
        author = "SonicDX12";
        url = "https://github.com/SonicDX12/SteamController-Android";
      }
      {
        id = "eu.darken.porter";
        name = "Porter";
        author = "d4rken-org";
        url = "https://github.com/d4rken-org/porter";
      }
      {
        # FOSS OpenCode client against the m920q OpenCode server, updated by
        # Obtainium; the official Play-only companion is in the aurora lane.
        # Pairing: `opencode pair --url ...` on the host prints the QR (see
        # manual).
        id = "io.github.beppe2880.opencodemobile";
        name = "OpenCode Mobile";
        author = "beppe2880";
        url = "https://github.com/beppe2880/opencode-mobile";
      }
      {
        # Keyboard of the fleet. Bench-verified id: the 0.1.30 release APK's
        # applicationId governs (no launcher activity, so the launcher audit
        # never sees IMEs). Single universal APK per release: no ABI pinning.
        id = "org.futo.inputmethod.latin";
        name = "FUTO Keyboard";
        author = "futo-org";
        url = "https://github.com/futo-org/android-keyboard";
      }
      {
        # Weather app of the fleet, Obtainium rather than the fdroid lane: the
        # official F-Droid repo only publishes the free-network flavor, which
        # drops GeoSphere Austria (the national source carrying official
        # alerts). Pin the arm64-v8a asset; the universal APK re-picks flavors
        # on every update. First install was an adb sideload of the same
        # upstream build, certificate 29d435f7..., so updates land in place.
        id = "org.breezyweather";
        name = "Breezy Weather";
        author = "breezy-weather";
        url = "https://github.com/breezy-weather/breezy-weather";
        apkFilterRegEx = "^breezy-weather-arm64-v8a-.*\\.apk$";
      }
    ];

    # Play-only proprietary apps, installed through Aurora Store's anonymous
    # session so no Google account or Play signer ever lands on the phone.
    # The Steam community app stays here; the controller app needs only Porter.
    aurora = [
      # Communication
      "org.thoughtcrime.securesms"
      "com.discord"
      "org.telegram.messenger"
      "com.reddit.frontpage"
      "com.instagram.android"
      "fr.vinted"
      "com.ticketswap.ticketswap"

      # Work and remote play (Intune/Outlook/Teams/AnyConnect/Azure
      # authenticator never made the cut: enrollment and push need Play
      # services)
      "com.valvesoftware.android.steam.community"

      # Productivity
      "com.x8bit.bitwarden"
      "md.obsidian"
      "com.github.android"
      "com.openai.chatgpt"
      "com.deepl.mobiletranslator"
      "com.chess"

      # Media
      "com.spotify.music"
      "com.soundcloud.android"
      "tv.twitch.android.app"
      "app.symfonik.music.player" # navidrome client against m920q

      # Hardware companions
      "com.philips.lighting.hue2"
      "com.sony.songpal.mdr"
      "com.garmin.connectiq"
      "com.garmin.android.apps.connectmobile"
      "com.harman.ble.jbllink"
      "com.lenbrook.sovi.bluesound"

      # Banks and finance
      "at.spar.app"
      "com.austrianapps.ventocom.hofer"
      "at.wuestenrot.klickmal.android"

      # Government and health
      "at.digitalerimpfpass.app"
      "at.itsv.mobile.meineoegk"
      "at.valida.vorsorgeportal"

      # Travel, mobility, daily life
      "at.wienerlinien.wienmobillab"
      "at.westbahn.app"
      "at.oebb.ts"
      "de.nextbike"
      "com.airbnb.android"
      "com.rentalcars.handset"
      "at.lieferservice.android"
      "com.mcdonalds.mobileapp"
      "com.app.tgtg"
      "at.energieag.fairteiler"
      "at.is24.android"
      "com.greencopper.novarock"
      "com.plannet.milesandmoreapp"
      "de.avm.android.myfritz2"
      "com.limebike"

      # Services and utilities
      "com.shazam.android"
      "com.duckduckgo.mobile.android"
      "com.overlook.android.fing"
      "com.intsig.camscanner"
      "com.keepa.mobile"
      "io.homeassistant.companion.android" # Obtainium candidate at bench
      "com.otp.octopilauncher"
      "ch.protonmail.android"
      "com.veridonia.app"
      "com.tellm.android.app"
      "at.post.app"

      # OpenCode's official Play-only companion: Aurora installs it without a
      # Google account and it needs no Play services. The Obtainium client
      # stays as the FOSS fallback.
      "ai.opencode.mobilecode"

      # Splitting and streaming
      "splid.teamturtle.com.splid"
      "com.tribab.tricount.android"
      "com.Splitwise.SplitwiseMobile"

      # Games (paid titles come through the user's own Play entitlement)
      "com.wizards.mtga"
      "com.playdigious.deadcells.mobile"
    ];

    # Steps no manifest row can express: sign-ins, patcher runs, first-boot
    # grants. `pixel-provision` prints this checklist at the end of `apply`.
    manual = [
      "Sideload Obtainium itself from github.com/ImranR98/Obtainium/releases once, then run `pixel-provision links` and import the bulk obtainium://apps/ link it prints."
      "Thunderbird: the F-Droid lane installs the app, but the mailbox.org account is in-app setup because Android has no declarative account interface. Use felix@schausberger.dev, IMAP imap.mailbox.org:993 SSL/TLS, SMTP smtp.mailbox.org:465 SSL/TLS, and the phone's own mailbox.org app password (All settings > Security > Email app-passwords), never the main password."
      "Aurora Store first run: anonymous session, then install the lane list; updates happen on-device from then on. An install parked at \"Installing\" after a missed prompt never recovers on its own: `pixel-provision reset-aurora <profile>` clears that profile's Aurora data (and its anonymous session) so the next install prompts again."
      "Play-dependent banking, government and travel apps live in the private space, TF Bank included; the owner's Aurora lane keeps only the apps that stay in this profile."
      "Tailscale: sign in and enroll the 10a on the tailnet; with MagicDNS the fleet resolves pixel-10a. Keep Use Tailscale DNS settings on: without it the VPN carries no resolvers and MagicDNS names such as m920q.tailf2f0ca.ts.net stop resolving. The tailnet's sole global nameserver is AdGuard Home at 100.105.37.12 with Override local DNS on, so roaming queries use AdGuard; AdGuard falls back to plain resolvers when its DoH upstreams fail. Each Android user is its own node (owner pixel-10a, private space pixel-10a-private) because Android VPNs are per-user."
      "Seedvault: exclude Tailscale from app backups (Settings > System > Backup > Backup status > three-dot menu > Exclude apps). Without the exclusion every full backup kills the owner's Tailscale process: Tailscale's full-backup rules exclude every domain, the backup measures zero bytes, Seedvault rejects the package as NO_DATA, and the framework kills the backup-agent host process, which is the live app; always-on VPN is a start trigger and does not restart it. Reproduced with 'bmgr backupnow com.tailscale.ipn' on 2026-11-11; the private space tunnel is unaffected because backups run for the owner. Tailscale's backup data is empty, so the exclusion loses nothing."
      "Immich and Nextcloud: sign in against https://photos.schausberger.dev and https://cloud.schausberger.dev; both names resolve only through the tailnet's AdGuard rewrites (album/exam challenges happen inside the app)."
      "Material Files (F-Droid lane) reads the dufs shares: add https://files.schausberger.dev (HTTPS, Basic auth; username schausberger and the dufs password from sops) for read/write file access and https://archive.schausberger.dev (username archive) read-only. Both names resolve only through the tailnet's AdGuard rewrites; dufs has no file locking, so keep Syncthing for the Obsidian vault."
      "UPM runs the patch flows (ReVanced, Morphe, Reseam bundles) and strips the Google dependencies from the patched targets, so patched apps run without Play services: the Morphe-built Maps (org.ungoogled.android.apps.maps) and Car2Go are installed and bench-verified on the 10a. Pin the arm64-v8a asset to keep updates on the Tensor G4 flavor."
      "Pixel Camera gallery: the 1.1.3 Morphe bundle (morphe-patches-pixelcamera-1.1.3.mpp) never reaches its gallery hook on GrapheneOS because Llys.b hard-gates on com.google.android.apps.photos and the review intent carries only secure_mode_ids; the installed camera is a local repack of the UPM output that fakes the Photos presence in that check and rewrites hwb.w to ACTION_VIEW content://media/external/file/<id> for app.alextran.immich. Rebuild the repack after every UPM camera patch, page-align the native libraries, and sign it with UPM's keystore and `apksigner --alignment-preserved` so the in-place install keeps the camera data. Immich is untouched, updates through Obtainium, and has no secure-review activity, so lock-screen review stops at the keyguard bouncer."
      "Porter: start once via its wireless-debugbing flow; the service stops on device restart, so reopen it after a reboot before SteamController talks to the controller."
      "Re-add the remaining PWA shortcuts the 9a had under its webapk stubs, from Vanadium; do not resurrect the Collie bridge PWA (OpenCode runs native now)."
      "OpenCode (official app from the aurora lane; the Obtainium client is the FOSS fallback): run `opencode pair --url https://m920q.tailf2f0ca.ts.net:8444` on m920q and scan the printed QR; approvals, questions and diffs then arrive in the app, with notifications handled natively."
      "Government-app account sign-ins happen in-app on first use; open items recorded on the bench live as comments next to their lane rows."
    ];
  };

  # The private space is the Play/Google-services profile: the owner stays
  # free of sandboxed Play, and most banking/travel apps that need Play run
  # here. The settings above are shared. Main-profile apps come in through
  # Settings > Security & privacy > Private space > Install available apps
  # (FUTO Keyboard); it copies the APK, not the data.
  privateSpace = {
    lanes = {
      fdroid = [
        "org.fdroid.fdroid"
        "com.aurora.store"
      ];

      obtainium = [
        {
          id = "com.tailscale.ipn";
          name = "Tailscale";
          author = "tailscale";
          url = "https://github.com/tailscale/tailscale-android";
        }
        {
          id = "org.futo.inputmethod.latin";
          name = "FUTO Keyboard";
          author = "futo-org";
          url = "https://github.com/futo-org/android-keyboard";
        }
      ];

      # Play-only apps that need sandboxed Google Play. Aurora's anonymous
      # session installs them without a Google account; add the account only
      # if an app insists on Play licensing or Gmail.
      aurora = [
        # Communication: WhatsApp needs FCM, so it lives where sandboxed Play
        # services are available; the owner copy has no push transport and
        # only polls its own socket.
        "com.whatsapp"

        # Banking and finance
        "at.erstebank.george"
        "de.number26.android"
        "de.traderepublic.app"
        "capital.scalable.droid"
        "com.paypal.android.p2pmobile"
        "de.xcom.flatexat"
        # TF Bank pairs one device per customer: unpair the previous install
        # in-app ("Unpair this device") before enrolling another profile, or
        # setup fails with the generic contact-support message.
        "se.tfbank.tfbankmobile.at"

        # Government
        "at.gv.oe.app"
        "at.gv.oe.awp.eausweise"

        # Travel, mobility and daily life
        "de.hafas.android.oebb"
        "com.austrian.connector.android"
        "com.ubercab"
        "at.sharetoo.sharing.app"
        "at.willhaben"
        "com.car2go"

        # Services and devices
        "com.x8bit.bitwarden"
        "chipolo.net.v3"

        # Learning
        "com.duolingo"
      ];

      manual = [
        "Install sandboxed Google Play services, Play Store and Android Auto from the GrapheneOS App Store inside the private space, with fel.schausberger@gmail.com signed into Play. Play services alone carry FCM push and the compatibility shims; the account is what makes Play Store installs and Play Integrity's basic verdict work, and this is the only profile allowed to sign in."
        "Use Settings > Security & privacy > Private space > Install available apps to copy main-profile apps into the space (FUTO Keyboard); it copies the APK, not the app data. The flow omits IMEs and some web builds, so the remaining clones come from the migration commands."
        "Grant Play services and WhatsApp an unrestricted battery exception in the private space, and unlock the private space after every reboot: push only arrives while it is unlocked."
        "WhatsApp currently runs in the owner profile, where it has no Play services and polls its own socket; the private-space copy is the intended FCM path but is not the installed one, and the owner copy is what the backup folder below comes from. If WhatsApp moves here, transfer the chat history first, keep the private space unlocked after a reboot so push keeps arriving, and re-share the backup folder from this profile."
        "WhatsApp backups: the installed copy is in the owner profile, where there is no Google Play services and no Google account, so the Chat backup screen has no Google Drive setting — only the local backup. The only backup that reports a WhatsApp failure in this profile is Seedvault (Android's system backup); exclude WhatsApp there (Settings > System > Backup > Backup status > three-dot menu > Exclude apps). The owner's Syncthing-Fork shares Android/media/com.whatsapp/WhatsApp/Databases as send-only with the m920q under the folder ID whatsapp-backups; grant All Files Access (or pick the folder through the system picker) and accept the share. The m920q keeps 30 days of staggered versions in /per/mnt/data/backups/whatsapp. The local msgstore.db.crypt14 is restored by placing it back in the same folder; the 64-digit key only applies to an encrypted cloud backup."
        "The WhatsApp database backup excludes media; the Media tree stays on the phone. If WhatsApp is later moved to the private space for FCM push, the folder has to be re-shared from that profile's Syncthing-Fork because Android storage is per-user."
        "Banking and government apps re-bind the device. SMS and call verification happen in the owner profile; the cross-profile clipboard carries codes."
        "Aegis stays in the owner; banking logins in the private space use the owner's Aegis, with the code copied across the shared clipboard."
        "FUTO Keyboard is also in the private lane; the owner keeps its working copy. Duolingo is private-lane only. Spotify, Telegram and Aegis stay in the owner. Gmail is not installed in the private space: it needs the Google account, and Proton Mail stays in the owner."
        "Tailscale: the private space is a separate node. Rename it to pixel-10a-private in the admin console (node names follow the phone's global device name, so a second login inherits the owner's), disable key expiry for it and keep Use Tailscale DNS settings on for MagicDNS."
        "UPM stays in the owner: it patches the apps that must run without Play services, and the private space has sandboxed Play, so nothing here needs it."
        "The out-of-repo privacy lane (~/.config/pixel-provision/private-apps.json) is merged into this profile's Aurora list by pixel-provision."
      ];
    };
  };

  # Dropped by decision (9a audit plus user sign-off), kept as documentation
  # so a later manifest pass does not silently resurrect them.
  dropped = [
    "app.morphe.android.youtube" # patched YouTube: not reinstated on the 10a
    "app.revanced.android.gms" # microG shim: unused; patched targets strip GMS directly
    "com.abdurazaaqmohammed.AntiSplit" # never reinstalled on the 10a; UPM covers the patch flows
    "app.revanced.manager"
    "app.revanced.manager.flutter"
    "com.cisco.anyconnect.vpn.android.avf"
    "com.azure.authenticator"
    "net.marinits.android.droidotp"
    "com.microsoft.windowsintune.companyportal"
    "com.microsoft.emmx"
    "com.microsoft.office.outlook"
    "com.microsoft.teams"
    "com.mobillium.airalo"
    "gov.dhs.cbp.pspd.mpc"
    "gov.dhs.cbp.esta"
    "com.anthropic.claude"
    "com.lexa.fakegps"
    "org.cromite.cromite" # third Chromium: Vanadium covers the engine natively
    "org.mozilla.fenix" # Play build; Vanadium covers browsing
    "org.mozilla.fennec_fdroid" # F-Droid fork of the same browser; dropped with the Play build
    "com.maxmpz.audioplayer"
    "com.maxmpz.audioplayer.unlock" # no Subsonic streaming; Symfonik is the client
    "moe.shizuku.privileged.api" # superseded by Porter (maintained Shizuku fork)
    "network.loki.messenger" # Session; user sign-off, not in use
    "app.morphe.manager" # dedicated Morphe manager: UPM bundles the Morphe runtime
    "app.reseam.manager" # dedicated Reseam manager: UPM bundles Reseam's runtime; reseam's 0.39.1 separately fixes the Too-many-sessions install failure

    # The privacy lane lives outside this repo: the manifest never carries
    # those ids; pixel-provision merges
    # ~/.config/pixel-provision/private-apps.json (ignored by the repo,
    # user-managed) into the private space's Aurora list at runtime.
  ];
}
