#!/bin/zsh --no-rcs
#
#   ./test/fleet-agent.zsh <Fleet server built by build-fleet-server.sh>
#
#   Runs all of Fleet on one Mac: the server, set up with the YAML from
#   docs/fleet.md, and Fleet's own agent, enrolled in it. Fleet installs
#   swiftDialog because of the guide's policy, a browser opens the real
#   self-service page and clicks Run, and this watches what happens.
#
#   ONLY FOR A MAC YOU'RE ABOUT TO THROW AWAY, like the ones GitHub Actions
#   hands out. It won't start anywhere else unless you set
#   THIS_MAC_IS_DISPOSABLE=yes. The server uses Fleet's development license,
#   which is only for testing.
#

if [[ "$GITHUB_ACTIONS" != "true" && "$THIS_MAC_IS_DISPOSABLE" != "yes" ]]; then
  print -u2 "This enrolls the Mac in a test server, so it only runs on disposable Macs."
  exit 2
fi

server="${1:A}"
cd "${0:A:h:h}" || exit 1
zmodload zsh/datetime
R=/private/tmp/fleet-agent
SHOTS=$R/windows
URL=https://localhost:8080
API=$URL/api/latest/fleet
TITLE="Acme Apps & Tools"
LOG=/private/var/log/mac-stack-check.log
version="${FLEET_VERSION:-v5.0.1}"
me=$(/usr/bin/id -un)
rm -rf $R; mkdir -p $SHOTS

pass=0 fail=0 started=$EPOCHSECONDS
say() { print -- "\n[$(( EPOCHSECONDS - started ))s] $1"; }
ok() { if eval "$2"; then print "  pass  $1"; (( pass++ )); else print "  FAIL  $1"; (( fail++ )); fi }
wait_for() {      # wait_for <seconds> <condition>
  local end=$(( EPOCHSECONDS + $1 ))
  while (( EPOCHSECONDS < end )); do eval "$2" >/dev/null 2>&1 && return 0; sleep 1; done
  return 1
}
get()  { /usr/bin/curl -fsS --cacert $R/cert.pem -H "Authorization: Bearer $token" "$API/$1"; }
window() { /usr/bin/pgrep -x Dialog; }
picture() { /usr/sbin/screencapture -x "$SHOTS/$1.png"; }
stop() {          # stop <reason>   something the rest depends on didn't happen
  print "\nStopping: $1"
  picture "stopped"
  print "\n--- Fleet server"; grep -vE '"level":"(debug|info)"|level=(debug|info)' $R/server.log | tail -15
  print "\n--- Fleet agent"; sudo tail -n 40 /var/log/orbit/orbit.stderr.log 2>/dev/null
  exit 1
}

# ---------------------------------------------------------------- the server
say "Starting Fleet $version on this Mac"
brew install --quiet mysql@8.4 redis jq > $R/brew.log 2>&1 || stop "Homebrew couldn't install MySQL and Redis"
MYSQL=$(brew --prefix mysql@8.4)/bin
$MYSQL/mysqld --initialize-insecure --datadir=$R/mysql > $R/mysql.log 2>&1
$MYSQL/mysqld --datadir=$R/mysql --socket=$R/mysql.sock --port=3306 --mysqlx=OFF >> $R/mysql.log 2>&1 &
redis-server --port 6379 --save "" > $R/redis.log 2>&1 &
wait_for 60 "$MYSQL/mysqladmin -uroot -S $R/mysql.sock ping" || stop "MySQL didn't start"
$MYSQL/mysql -uroot -S $R/mysql.sock -e "CREATE DATABASE fleet; CREATE USER fleet@'%' IDENTIFIED BY 'fleet'; GRANT ALL ON fleet.* TO fleet@'%';"

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout $R/key.pem -out $R/cert.pem -days 2 \
  -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" 2>/dev/null
export FLEET_MYSQL_ADDRESS=127.0.0.1:3306 FLEET_MYSQL_DATABASE=fleet FLEET_MYSQL_USERNAME=fleet FLEET_MYSQL_PASSWORD=fleet \
  FLEET_REDIS_ADDRESS=127.0.0.1:6379 FLEET_SERVER_ADDRESS=127.0.0.1:8080 FLEET_SERVER_CERT=$R/cert.pem FLEET_SERVER_KEY=$R/key.pem \
  FLEET_SERVER_PRIVATE_KEY=$(/usr/bin/openssl rand -base64 32) FLEET_SOFTWARE_INSTALLER_STORE_DIR=$R/installers FLEET_LOGGING_JSON=true
mkdir -p $R/installers; chmod +x "$server"
"$server" prepare db --no-prompt > $R/prepare.log 2>&1 || { tail -5 $R/prepare.log; stop "the database didn't get set up"; }
"$server" serve --dev_license > $R/server.log 2>&1 &
wait_for 90 "/usr/bin/curl -fsS --cacert $R/cert.pem $URL/healthz" || stop "the server didn't start"

npm install -g "fleetctl@${version#v}" >/dev/null 2>&1
fleetctl config set --address $URL --rootca $R/cert.pem >/dev/null
fleetctl setup --email admin@example.com --name Admin --password "$(/usr/bin/openssl rand -hex 16)Aa1!" --org-name Acme >/dev/null || stop "couldn't sign in to the server"
token=$(awk '/token:/{print $2; exit}' ~/.fleet/config)
fleetctl trigger --name maintained_apps >/dev/null 2>&1
wait_for 180 "get 'software/fleet_maintained_apps?query=swiftdialog&per_page=5' | grep -q swiftDialog" || stop "the app catalog didn't load"

# ---------------------------------------------------------------- the guide
say "Applying docs/fleet.md"
repo=$R/gitops
mkdir -p $repo/fleets $repo/platforms/macos/scripts $repo/platforms/all/icons
cp mac-stack-check.sh $repo/platforms/macos/scripts/
cp assets/icon.png $repo/platforms/all/icons/mac-stack-check.png
print -r -- "org_settings:
  org_info:
    org_name: Acme
  server_settings:
    server_url: $URL
controls:
labels:" > $repo/default.yml
{ print 'name: Workstations\ncontrols:\n'; awk '/^```yaml/{p=1; next} /^```/{p=0} p' docs/fleet.md; } > $repo/fleets/workstations.yml
fleetctl gitops -f $repo/default.yml -f $repo/fleets/workstations.yml > $R/gitops.log 2>&1 || { tail -5 $R/gitops.log; stop "Fleet didn't accept the guide's YAML"; }
fleet=$(get fleets | jq '.fleets[] | select(.name == "Workstations") | .id')
secret=$(/usr/bin/openssl rand -hex 24)
/usr/bin/curl -fsS --cacert $R/cert.pem -H "Authorization: Bearer $token" -X PATCH "$API/fleets/$fleet/secrets" \
  -d "{\"secrets\":[{\"secret\":\"$secret\"}]}" >/dev/null || stop "couldn't set the enroll secret"

# ---------------------------------------------------------------- the agent
say "Enrolling this Mac with Fleet's agent"
( cd $R && fleetctl package --type=pkg --fleet-desktop --enable-scripts --fleet-url=$URL \
    --fleet-certificate=$R/cert.pem --enroll-secret=$secret --outfile=$R/agent.pkg > $R/package.log 2>&1 )
[[ -s $R/agent.pkg ]] || { tail -8 $R/package.log; stop "the agent package wasn't built"; }
ok "swiftDialog isn't on this Mac yet" '[[ ! -e /usr/local/bin/dialog ]]'
sudo /usr/sbin/installer -pkg $R/agent.pkg -target / >/dev/null || stop "the agent didn't install"
wait_for 240 "get hosts | jq -e '.hosts[] | select(.status == \"online\")'" || stop "the Mac never enrolled"
print "  pass  it enrolled: $(get hosts | jq -r '.hosts[0] | "\(.os_version), agent \(.orbit_version // "?"), fleet \(.fleet_name // .team_name // "?")"')"; (( pass++ ))
wait_for 480 '[[ -x /usr/local/bin/dialog ]]' || stop "Fleet never installed swiftDialog"
print "  pass  Fleet installed swiftDialog by itself, because of the guide's policy: $(/usr/local/bin/dialog --version)"; (( pass++ ))

# ---------------------------------------------------------------- self-service
say "Opening self-service and clicking Run"
wait_for 120 'sudo test -s /opt/orbit/identifier' || stop "the agent never got its self-service address"
device=$(sudo cat /opt/orbit/identifier)
item() { /usr/bin/curl -fsS --cacert $R/cert.pem "$API/device/$device/software?self_service=1&per_page=50" \
  | jq -c --arg t "$TITLE" '.software[] | select((.display_name // .name) == $t)'; }
wait_for 180 '[[ -n "$(item)" ]]' || stop "$TITLE never showed up in self-service"
ok "$TITLE is in self-service" 'true'

mkdir -p $R/browser && ( cd $R/browser && npm init -y >/dev/null && npm install --no-fund --no-audit puppeteer-core > $R/npm.log 2>&1 )
cat > $R/browser/click.mjs <<'EOF'
import puppeteer from "puppeteer-core";
const [url, title, shots] = process.argv.slice(2);
const browser = await puppeteer.launch({
  executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", headless: false, defaultViewport: null,
  args: ["--ignore-certificate-errors", "--no-first-run", "--no-default-browser-check", "--window-position=0,25", "--window-size=1024,700"],
});
const page = (await browser.pages())[0];
await page.goto(url, { waitUntil: "networkidle2", timeout: 60000 });
await page.waitForFunction((t) => document.body.innerText.includes(t), { timeout: 60000 }, title);
await new Promise((r) => setTimeout(r, 1500));
await page.screenshot({ path: `${shots}/1 self-service.png` });
const clicked = await page.evaluate((t) => {
  const buttons = [...document.querySelectorAll("button")].filter((b) => /^(run|rerun)$/i.test(b.innerText.trim()));
  // The button that shares the smallest box with the title.
  let best = null, size = Infinity;
  for (const b of buttons) for (let e = b.parentElement; e; e = e.parentElement) {
    if (e.innerText.includes(t)) { if (e.innerText.length < size) { best = b; size = e.innerText.length; } break; }
  }
  if (best) best.click();
  return best ? best.innerText.trim() : `no Run button. Buttons: ${[...document.querySelectorAll("button")].map((b) => b.innerText.trim()).filter(Boolean).join(", ")}`;
}, title);
console.log(clicked);
await new Promise((r) => setTimeout(r, 20000));
await page.screenshot({ path: `${shots}/3 self-service afterward.png` });
await browser.close();
EOF
node $R/browser/click.mjs "$URL/device/$device/self-service" "$TITLE" "$SHOTS" > $R/click.log 2>&1 &
browser=$!
wait_for 90 "[[ -s $R/click.log ]]"
clickedAt=$EPOCHREALTIME
ok "a person can click Run (the page said: $(head -1 $R/click.log))" 'grep -qiE "^(run|rerun)$" $R/click.log'
grep -qiE '^(run|rerun)$' $R/click.log || { cat $R/click.log; stop "couldn't click Run"; }

ok "the window opens" 'wait_for 120 "[[ -n \"\$(window)\" ]]"'
openedAfter=$(( EPOCHREALTIME - clickedAt ))
sleep 4; picture "2 the window"
finished() { [[ "$(item | jq -r '.status')" == installed ]]; }
ok "Fleet marks it finished" 'wait_for 90 finished'
ok "and the window is still open after that" 'sleep 5; [[ -n "$(window)" ]]'
printf '        the window opened %.0f seconds after the click\n' $openedAfter
ok "it was handed to launchd, so Fleet's agent isn't waiting on it" 'sudo grep -q "Handed the window to launchd job" $LOG && ! sudo pgrep -f "install-script.sh"'
ok "it runs as the person, not as root" '[[ "$(ps -o user= -p $(window | head -1))" == ${me}* ]]'
ok "every row got checked" 'sudo grep -qE "Homebrew: [0-9]" $LOG && sudo grep -qE "Google Chrome: [0-9]" $LOG'
wait $browser

/usr/bin/osascript -e 'tell application "System Events"' -e "set frontmost of (first process whose unix id is $(window | head -1)) to true" -e 'delay 0.4' -e 'key code 36' -e 'end tell'
ok "Done closes it" 'wait_for 30 "[[ -z \"\$(window)\" ]]"'

say "$pass passed, $fail failed"
if (( fail )); then
  print "\n--- item"; item | jq .; print "\n--- script log"; sudo tail -n 30 $LOG; print "\n--- agent"; sudo tail -n 25 /var/log/orbit/orbit.stderr.log
fi
(( fail == 0 ))
