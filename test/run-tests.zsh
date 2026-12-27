#!/bin/zsh --no-rcs
#
#   ./test/run-tests.zsh
#
#   Checks how mac-stack-check.sh behaves when an MDM, sudo, or a person runs
#   it. Root, launchd, Jamf, and swiftDialog are all stand ins that live in a
#   temp folder, so it doesn't need admin rights and no real windows open. The
#   app and tool checks themselves run for real against this Mac.
#
T=$(/usr/bin/mktemp -d /private/tmp/mac-stack-check-test.XXXXXX) || exit 1
trap '/bin/rm -rf "$T"' EXIT
SRC="${0:A:h:h}/mac-stack-check.sh"
mkdir -p $T/{bin,log,run,lib}

cat > $T/bin/launchctl <<EOF
#!/bin/zsh
print -r -- "launchctl \$*" >> $T/calls.log
if [[ "\$1" == bootstrap ]]; then
  [[ -n "\$FAKE_LAUNCHD_FAILS" ]] && exit 5
  /usr/bin/plutil -lint "\$3" >> $T/calls.log
  /bin/cp "\$3" $T/last.plist
fi
exit 0
EOF
cat > $T/bin/sudo <<EOF
#!/bin/zsh
print -r -- "sudo \${@[1,5]}" >> $T/sudo.log
shift 4        # -n -u <user> -H
exec "\$@"
EOF
cat > $T/bin/jamf <<EOF
#!/bin/zsh
print -r -- "jamf \$*" >> $T/calls.log
[[ "\$*" == "policy -event install-swiftdialog" && -z "\$FAKE_JAMF_FAILS" ]] && /bin/cp $T/bin/dialog-real $T/bin/dialog
exit 0
EOF
cat > $T/bin/dialog-real <<EOF
#!/bin/zsh
[[ "\$1" == "--version" ]] && { print \${FAKE_DIALOG_VERSION:-3.1.0.4994}; exit 0; }
print -r -- "dialog \$*" >> $T/calls.log
/bin/cp "\$2" $T/last-dialog.json
sleep 2
exit 0
EOF
cat > $T/bin/scutil <<EOF
#!/bin/zsh
case "\$FAKE_CONSOLE" in
  "")   exec /usr/sbin/scutil "\$@" ;;
  none) print "  Name : loginwindow" ;;
  *)    print "  Name : \$FAKE_CONSOLE" ;;
esac
EOF
chmod +x $T/bin/*; cp $T/bin/dialog-real $T/bin/dialog

perl -pe "
  s/(?<![A-Z_])EUID/FAKE_EUID/g;
  s#/bin/launchctl#$T/bin/launchctl#g;
  s#/usr/bin/sudo#$T/bin/sudo#g;
  s#/usr/sbin/chown#/usr/bin/true#g;
  s#/usr/local/bin/jamf#$T/bin/jamf#g;
  s#/usr/local/bin/dialog#$T/bin/dialog#g;
  s#/usr/sbin/scutil#$T/bin/scutil#g;
  s#/private/var/log/#$T/log/#g;
  s#/private/var/run/#$T/run/#g;
  s#/Library/Application Support/\\\$\{JOB_LABEL\}#$T/lib/\\\$\{JOB_LABEL\}#g;
" $SRC > $T/msc.sh; chmod +x $T/msc.sh
zsh -n $T/msc.sh || exit 1

pass=0 fail=0
ok() { if eval "$2"; then print "  pass  $1"; (( pass++ )); else print "  FAIL  $1"; (( fail++ )); fi }
reset() { : > $T/calls.log; : > $T/sudo.log; rm -rf $T/last.plist $T/last-dialog.json $T/lib/*(N) $T/run/*(N) $T/log/*(N); cp $T/bin/dialog-real $T/bin/dialog; }
arg() { /usr/bin/plutil -extract ProgramArguments.$1 raw -o - $T/last.plist 2>/dev/null; }
title() { /usr/bin/plutil -extract title raw -o - $T/last-dialog.json 2>/dev/null; }
export FAKE_EUID=0
JOB=$T/lib/com.acme.mac-stack-check

print "Fleet and most MDMs: root, no arguments, no Terminal"
reset; $T/msc.sh </dev/null >$T/out 2>&1; rc=$?
ok "finishes right away with success" "(( $rc == 0 ))"
ok "hands off to launchd" "grep -q 'launchctl bootstrap system' $T/calls.log"
ok "the job's plist is valid" "grep -q ': OK' $T/calls.log"
ok "the job runs the copied script with --job" '[[ "$(arg 2)" == "'$JOB'/mac-stack-check.sh" && "$(arg 3)" == "--job" ]]'
ok "the window did not open inside the MDM's run" "! grep -q '^dialog' $T/calls.log"

print "The launchd job itself"
/bin/zsh --no-rcs "$(arg 2)" --job "" "" "" "" "" "" "" "" </dev/null >$T/out 2>&1; rc=$?
ok "opens the window and closes cleanly" "(( $rc == 0 )) && grep -q '^dialog' $T/calls.log"
ok "default title is Acme Apps & Tools" '[[ "$(title)" == "Acme Apps & Tools" ]]'
ok "checks ran as the person, through sudo" "grep -q -- '-n -u $(id -un) -H' $T/sudo.log"
ok "cleans up its own folder and lock" "[[ ! -e $JOB && ! -e $T/run/mac-stack-check.lock ]]"

print "Jamf Pro: root, / first, parameters 4 to 9"
reset; $T/msc.sh / MacName someone "Globex Tools" 15 5 "" "Ask in #it-help" custom-trigger </dev/null >$T/out 2>&1; rc=$?
ok "hands off to launchd" "(( $rc == 0 )) && grep -q 'launchctl bootstrap system' $T/calls.log"
ok "passes every parameter through" '[[ "$(arg 6)" == "Globex Tools" && "$(arg 7)" == 15 && "$(arg 8)" == 5 && "$(arg 9)" == "" && "$(arg 10)" == "Ask in #it-help" && "$(arg 11)" == custom-trigger ]]'

print "launchd refuses the job"
reset; FAKE_LAUNCHD_FAILS=1 $T/msc.sh </dev/null >$T/out 2>&1; rc=$?
ok "falls back to opening the window in place" "(( $rc == 0 )) && grep -q '^dialog' $T/calls.log"

print -- "--attach under an MDM"
reset; $T/msc.sh --attach </dev/null >$T/out 2>&1
ok "keeps the window in the run" "grep -q '^dialog' $T/calls.log && ! grep -q bootstrap $T/calls.log"

print "sudo from Terminal"
reset; script -q /dev/null $T/msc.sh >$T/out 2>&1 </dev/null
ok "stays attached when there is a Terminal" "grep -q '^dialog' $T/calls.log && ! grep -q bootstrap $T/calls.log"

print "swiftDialog missing"
reset; rm $T/bin/dialog; $T/msc.sh --attach </dev/null >$T/out 2>&1; rc=$?
ok "Jamf installs it with the trigger, then the window opens" "(( $rc == 0 )) && grep -q 'policy -event install-swiftdialog' $T/calls.log && grep -q '^dialog' $T/calls.log"
reset; rm $T/bin/dialog; mv $T/bin/jamf $T/bin/jamf-off; $T/msc.sh --attach </dev/null >$T/out 2>&1; rc=$?; mv $T/bin/jamf-off $T/bin/jamf
ok "without Jamf it stops and says where to get it" "(( $rc == 1 )) && grep -q 'swiftDialog/swiftDialog/releases' $T/out"
reset; FAKE_DIALOG_VERSION=2.5.6.4805 $T/msc.sh --attach </dev/null >$T/out 2>&1; rc=$?
ok "an old swiftDialog is caught" "(( $rc == 1 )) && grep -q 'too old' $T/out"

print "Who is logged in"
reset; FAKE_CONSOLE=none $T/msc.sh --attach </dev/null >$T/out 2>&1; rc=$?
ok "no one logged in: nothing to show, no error" "(( $rc == 0 )) && ! grep -q '^dialog' $T/calls.log"
reset; FAKE_EUID=502 FAKE_CONSOLE=daemon $T/msc.sh --status </dev/null >$T/out 2>&1; rc=$?
ok "running as someone else without root is refused" "(( $rc == 1 )) && grep -q 'or with sudo' $T/out"
reset; FAKE_EUID=501 $T/msc.sh --detach </dev/null >$T/out 2>&1; rc=$?
ok "--detach without root explains itself" "(( $rc == 1 )) && grep -q 'needs root' $T/out"

print "\n$pass passed, $fail failed"
(( fail == 0 ))
