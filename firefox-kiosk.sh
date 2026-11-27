#!/usr/bin/env bash
# firefox-kiosk.sh: show fullscreen website in Firefox based browsers without --kiosk.
#
#   F11     leave / re-enter fullscreen
#   Ctrl+Q  quit this window's browser
#
#   ./open-site.sh        # opens $url (default https://duckduckgo.com)
#   ./open-site.sh https://example.com
#   ./open-site.sh https://example.com
#
# It uses its own profile (./[BROWSER]-kiosk), so normal
# profile and session are not touched. Cookies and site storage persist; open
# tabs do not. Fullscreen comes from the AutoFullscreen add-on, which this
# script downloads and preinstalls into that profile only.
set -euo pipefail

die() { printf '%s: %s\n' "${0##*/}" "$*" >&2; exit 1; }

# https://addons.mozilla.org/firefox/addon/autofullscreen/ (MIT license), pinned
addon_id='{d320c473-63c2-47ab-87f8-693b1badb5e3}'
addon_url='https://addons.mozilla.org/firefox/downloads/file/4274512/autofullscreen-1.0.0.3resigned1.xpi'
addon_sha256='23dd1668c0649120d116377e627f64fcb9adaa07c206619d387d13ca41c41495'

# Should work with all firefox-based browsers
browser="zen-browser" # SET TO BROWSER
if [[ -z $browser ]] || ! command -v "$browser" >/dev/null; then
    die "browser not found: ${browser:-firefox or zen-browser}"
fi

# One profile per browser: opening one browser's profile in another can prompt.
name=${browser##*/}
profile_dir=${KIOSK_PROFILE:-$PWD/${name%-browser}-kiosk}
[[ $profile_dir == /* ]] || profile_dir="$PWD/$profile_dir"
marker="$profile_dir/.site-kiosk-profile"

url=https://duckduckgo.com
if [[ $# -eq 1 && -n $1 && $1 != -* ]]; then
    url=$1
fi
[[ $url == *://* || $url == about:* ]] || url="https://$url"

# This script deletes session files, so never accept a profile it did not create.
if [[ -d $profile_dir && ! -e $marker && -n $(ls -A "$profile_dir") ]]; then
    die "refusing to use $profile_dir: not empty and not created by this script"
fi
mkdir -p "$profile_dir"
: > "$marker"

# Do not rewrite files underneath a running instance.
if [[ -L $profile_dir/lock ]]; then
    lock=$(readlink "$profile_dir/lock")
    pid=${lock##*+}
    if [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        die "already open (PID $pid). Close it first."
    fi
fi

# Some of these are probably not needed, TODO: cleanup
cat > "$profile_dir/user.js" <<'PREFS'
// Preinstalled add-on: enabled without asking, and kept at the pinned version
user_pref("extensions.autoDisableScopes", 0);
user_pref("extensions.startupScanScopes", 1);
user_pref("extensions.update.enabled", false);

// Fullscreen and quitting
user_pref("browser.fullscreen.autohide", true);
user_pref("browser.warnOnQuit", false);
user_pref("browser.warnOnQuitShortcut", false);
user_pref("browser.tabs.warnOnClose", false);

// No setup screens, prompts, welcome pages or distro (Manjaro) start pages
user_pref("termsofuse.bypassNotification", true);
user_pref("browser.preonboarding.enabled", false);
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("datareporting.healthreport.uploadEnabled", false);
user_pref("datareporting.usage.uploadEnabled", false);
user_pref("browser.aboutwelcome.enabled", false);
user_pref("trailhead.firstrun.didSeeAboutWelcome", true);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("startup.homepage_welcome_url", "");
user_pref("startup.homepage_welcome_url.additional", "");
user_pref("startup.homepage_override_url", "");
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.addons", false);
user_pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.features", false);
user_pref("app.normandy.enabled", false);
user_pref("toolkit.startup.max_resumed_crashes", -1);

// No session restore or its suggestion bar
user_pref("browser.startup.page", 0);
user_pref("browser.startup.couldRestoreSession.count", -1);
user_pref("browser.sessionstore.resume_from_crash", false);

// WebGPU, including on drivers the browser blocklists
user_pref("dom.webgpu.enabled", true);
user_pref("gfx.webgpu.ignore-blocklist", true);

// Grant persistent storage without asking (ANY site opened in THIS profile)
user_pref("dom.storageManager.prompt.testing", true);
user_pref("dom.storageManager.prompt.testing.allow", true);

// Zen only (Firefox ignores these): skip welcome, hide sidebar and toolbar
user_pref("zen.welcome-screen.seen", true);
user_pref("zen.updates.show-update-notification", false);
user_pref("zen.view.compact.enable-at-startup", true);
user_pref("zen.view.compact.hide-tabbar", true);
user_pref("zen.view.compact.hide-toolbar", true);
user_pref("zen.view.borderless-fullscreen", true);
PREFS

# Download the add-on (only when missing or altered) into the profile.
checksum_ok() {
    [[ -f $1 ]] && printf '%s  %s\n' "$addon_sha256" "$1" | sha256sum --check --status
}
addon_file="$profile_dir/extensions/$addon_id.xpi"
if ! checksum_ok "$addon_file"; then
    command -v wget >/dev/null || die "wget is not installed (sudo pacman -S wget)"
    mkdir -p "$profile_dir/extensions"
    download="$profile_dir/autofullscreen.download"
    wget -q -O "$download" "$addon_url" || { rm -f -- "$download"; die "could not download the add-on"; }
    checksum_ok "$download" || die "add-on checksum mismatch, not installed: $download"
    mv -f -- "$download" "$addon_file"
fi

# A just-added add-on can start before the window exists and miss it.
# Register it first in a headless run that quits by itself.
# Then the visible launch runs it after the window is up.
registered() { grep -qF "$addon_id" "$profile_dir/extensions.json" 2>/dev/null; }
if ! registered; then
    timeout 60 "$browser" --headless --no-remote --profile "$profile_dir" \
        --screenshot "$profile_dir/setup.png" 'data:text/html,setup' >/dev/null 2>&1 || true
    rm -f -- "$profile_dir/setup.png"
    registered || printf '%s: warning: add-on not registered; the window may not be fullscreen\n' "${0##*/}" >&2
fi

# Start clean every time: no old tabs, no restore bar, no saved window state.
rm -rf -- "$profile_dir/sessionstore.jsonlz4" \
          "$profile_dir/sessionstore-backups" \
          "$profile_dir/zen-sessions.jsonlz4" \
          "$profile_dir/zen-sessions-backup" \
          "$profile_dir/xulstore.json"

exec "$browser" --no-remote --profile "$profile_dir" --url "$url"
