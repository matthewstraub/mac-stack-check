#!/bin/zsh --no-rcs
#
#   ./test/on-a-real-mac.zsh
#
#   Opens the real window on a real Mac and watches what happens. The script
#   runs as root from a LaunchDaemon with no Terminal, which is how Jamf's and
#   Fleet's agents run things. It installs and removes things while the window
#   is open, and clicks Done by pressing Return.
#
#   Made for a Mac you're about to throw away, like the ones GitHub Actions
#   hands out. It won't start anywhere else unless you set
#   THIS_MAC_IS_DISPOSABLE=yes.
#

if [[ "$GITHUB_ACTIONS" != "true" && "$THIS_MAC_IS_DISPOSABLE" != "yes" ]]; then
  print -u2 "This adds and removes apps as root, so it only runs on disposable Macs."
  print -u2 "For your own Mac, use ./test/run-tests.zsh instead."
  exit 2
fi

cd "${0:A:h:h}" || exit 1
zmodload zsh/datetime
SCRIPT="$PWD/mac-stack-check.sh"
R=/private/tmp/real-check
SHOTS=$R/windows
LOG=/private/var/log/mac-stack-check.log
JOB=com.acme.mac-stack-check
JOB_DIR="/Library/Application Support/$JOB"
LOCK=/private/var/run/mac-stack-check.lock
me=$(/usr/bin/id -un)
sudo /bin/rm -rf $R $LOG; mkdir -p $SHOTS

pass=0 fail=0
ok() { if eval "$2"; then print "  pass  $1"; (( pass++ )); else print "  FAIL  $1"; (( fail++ )); fi }
in_log() { sudo grep -qF -- "$1" $LOG 2>/dev/null; }
wait_for() {      # wait_for <seconds> <condition>
  local end=$(( EPOCHSECONDS + $1 ))
  while (( EPOCHSECONDS < end )); do eval "$2" && return 0; sleep 0.5; done
  return 1
}
window() { /usr/bin/pgrep -x Dialog; }
picture() { /usr/sbin/screencapture -x "$SHOTS/$1.png"; }
press() {         # press <key code>, in the open window
  /usr/bin/osascript -e 'tell application "System Events"' \
    -e "set frontmost of (first process whose unix id is $(window | head -1)) to true" -e 'delay 0.4' -e "key code $1" -e 'end tell'
}
# launchd keeps a finished job on its list until the next launch or a restart,
# so this checks that it isn't running rather than that it's gone.
running() { sudo launchctl print system/$JOB 2>/dev/null | grep -q "state = running"; }
all_closed() { [[ -z "$(window)" ]] && ! sudo test -e "$JOB_DIR" && ! sudo test -e $LOCK && ! running; }

# agent <name> [arguments]   runs the script as root from a LaunchDaemon. Sets
# rc and took, in seconds.
agent() {
  local name=$1 label="test.check.$1" started; shift
  {
    print '#!/bin/zsh --no-rcs'
    print -r -- "${(qq)SCRIPT} ${(j: :)${(qq)@}} </dev/null > $R/$name.out 2>&1"
    print -r -- "print \$? > $R/$name.rc"
  } > $R/$name.sh
  cat > $R/$name.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$label</string><key>RunAtLoad</key><true/>
<key>ProgramArguments</key><array><string>$R/$name.sh</string></array></dict></plist>
EOF
  sudo /usr/sbin/chown root:wheel $R/$name.plist $R/$name.sh
  sudo /bin/chmod 644 $R/$name.plist; sudo /bin/chmod 755 $R/$name.sh
  started=$EPOCHREALTIME
  sudo /bin/launchctl bootstrap system $R/$name.plist
  wait_for 60 "[[ -s $R/$name.rc ]]"
  took=$(( EPOCHREALTIME - started ))
  rc=$(cat $R/$name.rc 2>/dev/null || print "timed out")
  sudo /bin/launchctl bootout system/$label 2>/dev/null
}

print "\nThis Mac: macOS $(sw_vers -productVersion), swiftDialog $(/usr/local/bin/dialog --version), signed in as $me"

# ---------------------------------------------------------------- accuracy
print "\nIs it right?"
$SCRIPT --status > $R/person.txt 2>$R/person.err; personRC=$?
sudo $SCRIPT --status > $R/root.txt 2>$R/root.err; rootRC=$?
rows() { sed -n '/^APPLICATIONS/,/^Missing/p' "$1"; }
ok "works for a regular person" '(( personRC == 0 )) && [[ -n "$(rows $R/person.txt)" ]]'
ok "root sees exactly the same versions the person does" '(( rootRC == 0 )) && [[ "$(rows $R/root.txt)" == "$(rows $R/person.txt)" ]]'

shell=$(/usr/bin/dscl . -read "/Users/$me" UserShell | awk '{print $2}')
wrong="" checked=0
for pair in "Homebrew:brew" "GitHub CLI:gh" "Git LFS:git-lfs" "Node.js:node" "pnpm:pnpm" "uv:uv" "AWS CLI:aws" "Terraform:terraform"; do
  name=${pair%%:*} cmd=${pair##*:}
  row=$(grep "^$name: " $R/root.txt)
  truth=$(/usr/bin/env -i HOME=$HOME USER=$me LOGNAME=$me SHELL=$shell TERM=xterm-256color PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    $shell -l -i -c "command -v $cmd && $cmd --version" </dev/null 2>/dev/null)
  where=$(print -r -- "$truth" | grep -m1 "^/")
  if [[ -z "$where" ]]; then
    [[ "$row" == *"NOT INSTALLED"* ]] || wrong+=" [$row, but Terminal has none]"
  else
    version=$(print -r -- "$row" | sed -E "s/^$name: ([^ ]+).*/\1/")
    [[ "$row" == *" at $where" && "$truth" == *"$version"* ]] || wrong+=" [$row, but Terminal says $where]"
  fi
  (( checked++ ))
done
ok "all $checked dev tools match what this person's own shell runs ($shell)" '[[ -z "$wrong" ]]'
[[ -n "$wrong" ]] && print "        $wrong"
for app in "Google Chrome" Firefox; do
  [[ -d "/Applications/$app.app" ]] || continue
  v=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "/Applications/$app.app/Contents/Info.plist")
  ok "$app's version is right ($v)" 'grep -qF "$app: $v" $R/root.txt'
done

# ---------------------------------------------------------------- opened by an MDM
print "\nOpened the way Fleet does it (root, no arguments, no Terminal)"
sudo /bin/rm -rf /Applications/Figma.app
agent fleet
ok "the MDM's run is over right away (${took%.*}.${${took#*.}[1]} seconds)" '[[ $rc == 0 ]] && (( took < 6 ))'
ok "the window opens after that, and stays open" 'wait_for 30 "[[ -n \"\$(window)\" ]]" && sleep 4 && [[ -n "$(window)" ]]'
ok "launchd has it now, not the MDM" running
ok "the window runs as the person, not as root" '[[ "$(ps -o user= -p $(window | head -1))" == ${me}* ]]'
picture "1 opened by an agent"

print "\nWhile it's open"
sudo mkdir -p /Applications/Figma.app/Contents
sudo /usr/bin/plutil -create xml1 /Applications/Figma.app/Contents/Info.plist
sudo /usr/bin/plutil -insert CFBundleShortVersionString -string 99.1 /Applications/Figma.app/Contents/Info.plist
sudo /usr/bin/plutil -insert CFBundleIdentifier -string com.figma.Desktop /Applications/Figma.app/Contents/Info.plist
ok "a newly installed app turns up by itself" 'wait_for 60 "in_log \"Figma changed from Not installed to 99.1\""'
sleep 3; picture "2 after an app was installed"
sudo /bin/rm -rf /Applications/Figma.app
if ! grep -q "^pnpm: NOT" $R/root.txt; then
  print "  skip  pnpm is already on this Mac"
elif npm install -g pnpm >/dev/null 2>&1; then
  ok "so does a real dev tool, installed with npm" 'wait_for 90 "in_log \"pnpm changed from Not installed to\""'
fi
ok "and a removed app goes back to missing" 'wait_for 60 "in_log \"Figma changed from 99.1 to Not installed\""'
agent again
ok "opening it twice brings the first one forward instead" '[[ $rc == 0 ]] && in_log "Already open on this Mac" && (( $(window | wc -l) == 1 ))'

print "\nClosing it"
press 36
ok "Done closes it, and nothing is left behind" 'wait_for 30 all_closed && in_log "Closed with Done"'
ok "its temp files are gone too" '[[ -z "$(print -r -- /private/var/tmp/mac-stack-check.*(N))" ]]'

# ---------------------------------------------------------------- Jamf Pro
print "\nOpened the way Jamf does it (/ first, then parameters)"
agent jamf / "Test Mac" "$me" "Globex Tools" 10 1 "" "Questions? Ask in #it-help" ""
wait_for 30 '[[ -n "$(window)" ]]'; sleep 3; picture "3 with Jamf parameters"
json=$(print -r -- /private/var/tmp/mac-stack-check.*/dialog.json(N[1]))
[[ -n "$json" ]] || json=$(sudo sh -c 'ls /private/var/tmp/mac-stack-check.*/dialog.json' 2>/dev/null | head -1)
ok "the title comes from parameter 4" '[[ "$(sudo plutil -extract title raw "$json")" == "Globex Tools" ]]'
ok "the extra line comes from parameter 8" 'sudo plutil -extract message raw "$json" | grep -qF "Ask in #it-help"'
ok "it closes by itself after the minute in parameter 6" 'wait_for 90 all_closed && in_log "Open for 1 minutes, closing the window"'

# ---------------------------------------------------------------- a person
print "\nOpened by a person, with no admin rights"
$SCRIPT > $R/window.out 2>&1 &
ok "the window opens" 'wait_for 30 "[[ -n \"\$(window)\" ]]"'; sleep 4; press 36
ok "and closes cleanly" 'wait_for 30 "[[ -z \"\$(window)\" ]]"; wait $!; grep -q "Closed with Done" $R/window.out'

print "\nThe swiftDialog installer"
sudo ./extras/install-swiftdialog.sh > $R/install.out 2>&1
ok "does nothing when it's current" 'grep -q "nothing to do" $R/install.out'
sudo ./extras/install-swiftdialog.sh "" "" "" 99.0 "" NOTTHETEAM > $R/install2.out 2>&1; installRC=$?
ok "won't install a package signed by someone else" '(( installRC == 1 )) && grep -q "Not installing" $R/install2.out'

print "\n$pass passed, $fail failed"
if (( fail )); then
  print "\n--- summary as root"; cat $R/root.txt $R/person.err $R/root.err
  print "\n--- log"; sudo tail -n 80 $LOG
fi
(( fail == 0 ))
