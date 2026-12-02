cask "velto" do
  version "0.6.0"
  sha256 "41bc92769583fb56dc9681e0f13287f9e6499ff49b8b25c2ad6db2841015651d"

  url "https://github.com/Varell-co/Velto/releases/download/v#{version}/Velto-#{version}-universal.zip"
  name "Velto"
  desc "Alerts, uptime, incidents and CI status in the menu bar and terminal"
  homepage "https://github.com/Varell-co/Velto"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "Velto.app"
  # The CLI ships inside the app, so the menu bar and the terminal always run the same version.
  binary "#{appdir}/Velto.app/Contents/Helpers/velto"

  # The app is ad-hoc signed and not notarized, so a quarantined copy will not open.
  # Clearing the flag for this one app is the opt-in trust decision made by installing the cask.
  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/Velto.app"],
        writable_paths: ["Velto.app"],
        writable_base:  :appdir
  end

  uninstall quit: "co.varell.velto"

  zap script: {
        executable:   "/bin/sh",
        args:         [
          "-c",
          <<~SH,
            "$1" claude disconnect >/dev/null 2>&1
            for service in co.varell.velto co.varell.velto.webhook; do
              while /usr/bin/security delete-generic-password -s "$service" >/dev/null 2>&1; do :; done
            done
          SH
          "velto-zap",
          "#{appdir}/Velto.app/Contents/Helpers/velto",
        ],
        must_succeed: false,
      },
      trash:  [
        "~/Library/Application Support/co.varell.velto",
        "~/Library/Preferences/co.varell.velto.plist",
      ]

  caveats <<~EOS
    If Velto is connected to Claude Code's status line, run `velto claude disconnect` before
    `brew uninstall`. `brew uninstall --zap velto` does this and also deletes stored credentials.
  EOS
end
