#!/bin/zsh --no-rcs
#
#   install-swiftdialog.sh
#
#   Installs swiftDialog when it's missing or older than the version you tested
#   with. Safe to run again and again: when the Mac is already current, it does
#   nothing.
#
#   For Jamf Pro, or any MDM that runs scripts as root. On Fleet you don't need
#   this, since swiftDialog is one of the Fleet-maintained apps.
#
#   Set these as Jamf script parameters, or edit the settings below:
#
#     4  Oldest version that's good enough
#     5  Package to download, from https://github.com/swiftDialog/swiftDialog/releases
#     6  Team ID the package has to be signed with
#
#   To move to a newer version later, change 4 and 5 together.
#
#   Exit codes
#     0  already current, or installed
#     1  the download failed, the signature didn't match, or the install failed
#

requiredVersion="${4:-3.1.0}"
downloadURL="${5:-https://github.com/swiftDialog/swiftDialog/releases/download/v3.1.1/dialog-3.1.1-5000.pkg}"
expectedTeamID="${6:-PWA5E9TQ59}"

dialogBin="/usr/local/bin/dialog"
logFile="/private/var/log/install-swiftdialog.log"

autoload -Uz is-at-least

log() {
  local line="$(/bin/date '+%Y-%m-%d %H:%M:%S')  $1"
  print -r -- "$line"
  { print -r -- "$line" >> "$logFile" } 2>/dev/null
}

tmpDir=""
cleanup() { [[ -n "$tmpDir" && -d "$tmpDir" ]] && /bin/rm -rf "$tmpDir"; }
trap cleanup EXIT

installedVersion() {
  [[ -x "$dialogBin" ]] || return 1
  "$dialogBin" --version 2>/dev/null | /usr/bin/tr -d '[:space:]'
}

current=$(installedVersion)
if [[ -n "$current" ]] && is-at-least "$requiredVersion" "$current"; then
  log "swiftDialog ${current} is already installed, nothing to do."
  exit 0
fi

if [[ "$(/usr/bin/id -u)" -ne 0 ]]; then
  log "Installing needs root. Run this with sudo or from your MDM."
  exit 1
fi

if [[ -n "$current" ]]; then
  log "swiftDialog ${current} is older than ${requiredVersion}, updating."
else
  log "swiftDialog isn't installed, installing it."
fi

tmpDir=$(/usr/bin/mktemp -d /private/tmp/swiftdialog.XXXXXX) || { log "Could not create a temp folder."; exit 1; }
pkgPath="${tmpDir}/dialog.pkg"

log "Downloading ${downloadURL}"
if ! /usr/bin/curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 -o "$pkgPath" "$downloadURL" || [[ ! -s "$pkgPath" ]]; then
  log "The download failed. Check that this Mac can reach GitHub."
  exit 1
fi

# Check who signed it before anything runs as root.
actualTeamID=$(/usr/sbin/spctl -a -vv -t install "$pkgPath" 2>&1 \
  | /usr/bin/awk -F '(' '/origin=/ {print $NF}' | /usr/bin/tr -d '()')
if [[ "$actualTeamID" != "$expectedTeamID" ]]; then
  log "Not installing. Expected a package signed by ${expectedTeamID} and got '${actualTeamID:-no signature}'."
  exit 1
fi

if ! /usr/sbin/installer -pkg "$pkgPath" -target / >/dev/null 2>&1; then
  log "The installer failed."
  exit 1
fi

new=$(installedVersion)
if [[ -z "$new" ]] || ! is-at-least "$requiredVersion" "$new"; then
  log "The install finished, but swiftDialog reports '${new:-nothing}' and ${requiredVersion} is required. Check the download URL."
  exit 1
fi

log "swiftDialog ${new} is installed."
exit 0
