#!/bin/zsh --no-rcs
#
#   mac-stack-check.sh
#   Mac Stack Check: a live view of the apps and developer tools on a Mac
#
#   Version 1.0
#   https://github.com/matthewstraub/mac-stack-check
#
#   Opens one swiftDialog window listing every app and developer tool in the
#   catalog below, with the version installed on this Mac right now. The list
#   is a small local page shown in swiftDialog's web view: a sidebar with a
#   logo and clickable All, Applications, and Dev Tools filters with live
#   counts, and the list beside it. Every row is checked before the window
#   opens, so it appears already filled in. While it stays open, the script
#   keeps checking and writes new results to a data file the page picks up
#   every few seconds, without reloading.
#
#   Dev Tools are reported the way the person's terminal runs them. The script
#   starts their own login shell (as them, never as root), captures its PATH
#   and environment, and resolves each tool against that. A Node from nvm or a
#   pnpm from corepack therefore shows its own version rather than a managed
#   copy underneath. The summary for IT includes the resolved paths.
#
#   Try it. No MDM and no admin rights needed:
#
#     ./mac-stack-check.sh --demo      sample data, nothing on the Mac is checked
#     ./mac-stack-check.sh             this Mac's real results
#     ./mac-stack-check.sh --status    real results as text, with no window
#     ./mac-stack-check.sh --help      every option
#
#   To give it to everyone, offer it in your MDM's self service. The MDM runs
#   it as root, and most MDMs wait for one script to finish before starting the
#   next, so a window kept open inside that run would hold everything else up.
#   When no Terminal is attached, the script copies itself to
#   /Library/Application Support, hands the window to a one off launchd job,
#   and finishes within a second. The window stays open until someone clicks
#   Done, and the job's files are removed when it closes.
#
#   Jamf Pro can set these as script parameters. Other MDMs can't, so edit the
#   settings below instead. A parameter wins over the setting.
#
#     4  Window title
#     5  Seconds between checks, 10 or more
#     6  Close after this many minutes. Blank or 0 stays open.
#     7  Sidebar logo, as a file path or URL
#     8  Extra line under the message
#     9  Jamf trigger that installs swiftDialog when it's missing
#
#   Logs
#     Run by an MDM or with sudo   /private/var/log/mac-stack-check.log
#     Run by the person            ~/Library/Logs/mac-stack-check.log
#

###############################################################################
# Make it yours
###############################################################################
ORG_NAME="Acme"                   # goes in the window title
ORG_ID="com.acme"                 # names the launchd job: com.acme.mac-stack-check
WINDOW_TITLE="${4:-${ORG_NAME} Apps & Tools}"
SUPPORT_LINE="${8:-}"             # extra line under the message, like "Questions? Ask in #it-help."
WINDOW_ICON="${7:-}"              # sidebar logo, a file path or URL. Blank uses LOGO_SVG near the end.
ACCENT_LIGHT="#0b7285"            # color of the selected filter in light mode
ACCENT_DARK="#66d0e0"             # and in dark mode

###############################################################################
# Catalog: what the window lists
#
# One line per row:
#
#   kind|Display name|target|reinstall|extra|icon
#
# app rows are Applications and every other kind is Dev Tools. The window shows
# Applications first, sorted alphabetically by display name, then Dev Tools in
# the order listed here.
#
# kind
#   app       target is the .app path. Separate alternate names with ; and
#             the first one found wins. A copy in ~/Applications counts too.
#             extra (optional) is a bundle ID the app must have to count, for
#             when two different apps can end up with the same file name.
#   cli       target is the command name, resolved through the PATH of the
#             person's own shell. extra is the version argument, default
#             --version.
#   node      Node.js from the person's PATH plus the nvm their shell loads, on
#             one row. Shows as installed only when both are there, so use it
#             if everyone is on nvm, like "node|Node.js and nvm|node".
#   nvm       nvm on a row of its own, if you'd rather split it from Node.
#   clt       no target. Xcode Command Line Tools, or full Xcode if selected.
#   rosetta   no target.
#
# reinstall (optional, Jamf Pro only, and off until REINSTALL_ENABLED=1)
#   <trigger>      runs jamf policy -event <trigger>
#   appinstaller   Jamf App Installers or App Store title. There is no trigger
#                  to run, so inventory is submitted and the row shows
#                  Requested until Jamf redeploys it.
#
# icon (optional)
#   tile:<text>:<color>   a colored tile with up to three characters on it
#   <path or URL>         an image file, an app, or an image on the web. URLs
#                         are downloaded when the window opens.
#   embedded:<name>       an image stored in EMBEDDED_ICONS near the end
#   App rows use the app's own icon, so most don't need one. A row with no
#   usable image gets a small gray tile instead.
###############################################################################
CATALOG=(
  # Applications. The window sorts these on its own, so a new row can go
  # anywhere in this group.
  "app|1Password|/Applications/1Password.app"
  "app|Claude|/Applications/Claude.app"
  "app|Figma|/Applications/Figma.app"
  "app|Firefox|/Applications/Firefox.app"
  "app|Google Chrome|/Applications/Google Chrome.app"
  "app|Postman|/Applications/Postman.app"
  "app|Slack|/Applications/Slack.app"
  "app|Visual Studio Code|/Applications/Visual Studio Code.app"
  "app|Zoom|/Applications/zoom.us.app"

  # Dev Tools, shown in exactly this order.
  "clt|Xcode Command Line Tools||||tile:</>:#1864ab"
  "cli|Homebrew|brew|||tile:br:#b35c00"
  "cli|GitHub CLI|gh|||tile:gh:#343a40"
  "cli|Git LFS|git-lfs|||tile:lfs:#a61e4d"
  "cli|Node.js|node|||tile:js:#2b8a3e"
  "cli|pnpm|pnpm|||tile:pn:#d9480f"
  "cli|uv|uv|||tile:uv:#862e9c"
  "cli|AWS CLI|aws|||tile:aws:#364fc7"
  "cli|Terraform|terraform|||tile:tf:#5f3dc4"
  "rosetta|Rosetta||||tile:x86:#495057"
)

###############################################################################
# Settings
###############################################################################
SCRIPT_NAME="mac-stack-check"
SCRIPT_VERSION="1.0"
DIALOG_BIN="/usr/local/bin/dialog"
JAMF_BIN="/usr/local/bin/jamf"               # only used when it's there
JOB_LABEL="${ORG_ID}.${SCRIPT_NAME}"
JOB_DIR="/Library/Application Support/${JOB_LABEL}"   # the launchd job's script copy and plist

RECHECK_SECONDS="${5:-30}"
MAX_OPEN_MINUTES="${6:-0}"
DIALOG_TRIGGER="${9:-install-swiftdialog}"   # Jamf trigger that installs swiftDialog

# An MDM runs this as root. A person can also run it for themselves, without
# admin rights, in which case everything it writes stays in their own folders.
if (( EUID == 0 )); then
  LOG_FILE="/private/var/log/${SCRIPT_NAME}.log"
  LOCK_DIR="/private/var/run/${SCRIPT_NAME}.lock"
else
  LOG_FILE="${HOME}/Library/Logs/${SCRIPT_NAME}.log"
  LOCK_DIR="${${TMPDIR:-/private/tmp}%/}/${SCRIPT_NAME}.lock"
fi

# Sized to clear a pinned Dock on a 13 inch MacBook Air at default scaling.
WINDOW_WIDTH="960"
WINDOW_HEIGHT="600"
MESSAGE_FONT="size=15"
PRECHECK_WAIT=8            # seconds to check before opening; slower fills in live
WEB_POLL_MS=2000           # how often the page picks up new results
ENV_REFRESH_PASSES=10      # reread the person's shell environment every N passes
SHELL_TIMEOUT=20           # seconds their shell gets to start
PROBE_TIMEOUT=15           # seconds each version command gets
RECON_BEFORE_REPAIR=1      # submit inventory first so smart groups see what is missing
REINSTALL_ENABLED=0        # 1 adds a Reinstall Missing button. Jamf Pro only.

[[ "$RECHECK_SECONDS" == <-> ]] || RECHECK_SECONDS=30
(( RECHECK_SECONDS < 10 )) && RECHECK_SECONDS=10
[[ "$MAX_OPEN_MINUTES" == <-> ]] || MAX_OPEN_MINUTES=0

###############################################################################
# Sample data for --demo
#
# By display name. "missing" shows a red X, and "later <version>" starts out
# missing and turns up installed about 20 seconds in, so you can watch a row
# change by itself. A catalog row that isn't listed here shows as 1.0.
###############################################################################
typeset -gA DEMO_RESULTS=(
  "1Password"                 "8.12.48"
  "Claude"                    "18.35363.2"
  "Figma"                     "missing"
  "Firefox"                   "161.0.1"
  "Google Chrome"             "158.0.8127.108"
  "Postman"                   "11.48.4"
  "Slack"                     "4.53.292"
  "Visual Studio Code"        "1.149.0"
  "Zoom"                      "7.2.5"
  "Xcode Command Line Tools"  "27.2"
  "Homebrew"                  "7.0.22"
  "GitHub CLI"                "2.108.0"
  "Git LFS"                   "3.8.1"
  "Node.js"                   "26.15.1"
  "pnpm"                      "later 12.30.1"
  "uv"                        "0.14.0"
  "AWS CLI"                   "2.44.8"
  "Terraform"                 "1.17.3"
  "Rosetta"                   "Installed"
)
DEMO_NVM="0.42.0"

###############################################################################
# Internals
###############################################################################
zmodload zsh/datetime      # EPOCHSECONDS, strftime
zmodload zsh/system        # sysparams, for the real PID inside traps

cd / || exit 1

MAIN_PID=$sysparams[pid]
# Captured here because inside a zsh function $0 is the function's name.
SCRIPT_PATH=${0:A}
US=$'\x1f'                 # field separator for state and probe output
QUIET=0

typeset -ga CAT_KIND CAT_NAME CAT_TARGET CAT_FIX CAT_ARGS CAT_ICON
typeset -ga STATE_STATUS STATE_TEXT STATE_PATH USER_ENV
typeset -gA REQUESTED EMBEDDED_ICONS
typeset -ga AS_USER        # goes in front of a command to run it as the person
typeset -ga CAT_SECTION DISPLAY_ORDER

# Groups in display order: Applications, then Dev Tools.
SECTION_KEYS=(apps dev)

CONSOLE_USER="" USER_UID="" USER_HOME="" USER_SHELL="" USER_FULLNAME=""
USER_PATH="" USER_NVM_DIR="" ENV_SOURCE="" DEV_OK=0
WORK_DIR="" CMD_FILE="" JSON_FILE="" STATE_FILE="" REQUESTED_FILE=""
DIALOG_PID="" POLLER_PID="" RECON_PID="" NOTICE=""
LAST_CHECK_EPOCH=0 DEADLINE=0 FIRST_PASS=0 LOCK_HELD=0 EXIT_CODE=0 KEEP_WORKDIR=0 RUN_AS_JOB=0
MAC_HOST="" MAC_SERIAL="" MAC_MODEL="" MAC_CHIP="" MAC_OS=""
WINDOW_ICON_RESOLVED="" BUTTON2_ENABLED=0 EXIT_AFTER_REPAIR=0 REQUESTED_DIRTY=0
R_STATUS="" R_TEXT="" R_PATH="" R_VERSION="" APP_FOUND="" WEB_DIR="" LOGO_REL="" WEB_DIRTY=0 PRECHECK_PID="" PRECHECK_STARTED=0
DEMO=0 DEMO_STARTED=$EPOCHSECONDS SUMMARY_LOGIN=""

# Run by the person's login shell. The markers let the environment be read
# back cleanly no matter what their startup files print.
ENV_PROBE='printf "\n%s\n" "__STACK_ENV_BEGIN__"; /usr/bin/env; printf "%s\n" "__STACK_ENV_END__"'

# Runs as the user, with the environment captured from their shell. Takes
# groups of three arguments (row, command, version args) and prints one line
# per row as each finishes: row, result code, resolved path, version.
#   result codes: 0 found, 3 not on PATH, 4 Apple stub that needs Command
#   Line Tools (never executed, since that pops an install prompt), 124 timeout
IFS= read -r -d '' CLI_PROBE <<'PROBE'
dev_ok=$1
tmo=$2
shift 2
US=$'\x1f'
shims=" git python3 pip3 make clang clang++ gcc g++ cc c++ swift swiftc lldb svn "
# A version, plus a prerelease tag when there is one (1Password CLI betas
# report versions like 2.38.1-beta.02).
vre='[0-9]+(\.[0-9]+)+(-(alpha|beta|rc|pre|preview)[.0-9A-Za-z]*)?'
cd "$HOME" 2>/dev/null || cd /
out=$(/usr/bin/mktemp /tmp/mac-stack-check.XXXXXX) || exit 1
err="${out}.err"
while (( $# >= 3 )); do
  idx=$1
  cmd=$2
  vargs=$3
  shift 3
  p=$(whence -p "$cmd")
  if [[ -z "$p" ]]; then
    print -r -- "${idx}${US}3${US}${US}"
    continue
  fi
  if [[ "$dev_ok" != 1 && "$p" == /usr/bin/* && "$shims" == *" ${cmd} "* ]]; then
    print -r -- "${idx}${US}4${US}${p}${US}"
    continue
  fi
  "$p" ${=vargs} >"$out" 2>"$err" </dev/null &
  pid=$!
  ticks=0
  timed_out=0
  while kill -0 "$pid" 2>/dev/null; do
    if (( ticks >= tmo * 10 )); then
      kill -TERM "$pid" 2>/dev/null
      sleep 0.5
      kill -KILL "$pid" 2>/dev/null
      timed_out=1
      break
    fi
    sleep 0.1
    (( ticks++ ))
  done
  wait "$pid" 2>/dev/null
  if (( timed_out )); then
    print -r -- "${idx}${US}124${US}${p}${US}"
    continue
  fi
  v=""
  text=$(<"$out")
  [[ "$text" =~ "$vre" ]] && v=$MATCH
  if [[ -z "$v" ]]; then
    text=$(<"$err")
    [[ "$text" =~ "$vre" ]] && v=$MATCH
  fi
  print -r -- "${idx}${US}0${US}${p}${US}${v}"
done
/bin/rm -f "$out" "$err"
PROBE

# The window's page, split around the line the script writes in the middle:
#   WEB_HEAD, then <script>window.STACK_CONFIG = {...}; window.STACK_INITIAL = {...};</script>,
#   then WEB_TAIL.
# The page renders STACK_INITIAL right away, then loads data.js every few
# seconds as a script, which calls stackUpdate() with the latest results.
IFS= read -r -d '' WEB_HEAD <<'HTML'
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  :root {
    color-scheme: light dark;
    --text: #1d1d1f; --muted: #6e6e73; --line: rgba(0,0,0,0.08);
    --stripe: rgba(0,0,0,0.035); --hover: rgba(0,0,0,0.05);
    --accent: __ACCENT_LIGHT__; --active-bg: color-mix(in srgb, var(--accent) 12%, transparent);
    --ok: #34c759; --bad: #ff3b30; --warn: #ff9f0a; --idle: #8e8e93; --tile: #e8e8ed;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --text: #f5f5f7; --muted: #a1a1a6; --line: rgba(255,255,255,0.10);
      --stripe: rgba(255,255,255,0.04); --hover: rgba(255,255,255,0.06);
      --accent: __ACCENT_DARK__; --active-bg: color-mix(in srgb, var(--accent) 20%, transparent);
      --tile: #3a3a3c;
    }
  }
  html, body { margin: 0; height: 100%; background: Canvas; color: var(--text);
               font: 13px -apple-system, BlinkMacSystemFont, system-ui, sans-serif; cursor: default; }
  .app { display: flex; height: 100%; }
  .side { width: 190px; flex: none; padding: 10px 12px; box-sizing: border-box;
          border-right: 1px solid var(--line); display: flex; flex-direction: column;
          -webkit-user-select: none; user-select: none; }
  .logo { width: 56px; height: 56px; margin: 2px 0 14px 6px; }
  .tab { display: flex; justify-content: space-between; align-items: center;
         padding: 7px 10px; margin-bottom: 2px; border-radius: 7px; font-weight: 500; }
  .tab:hover { background: var(--hover); }
  .tab:focus-visible, .copy:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
  .tab.active { background: var(--active-bg); color: var(--accent); }
  .count { color: var(--muted); font-variant-numeric: tabular-nums; font-weight: 400; }
  .tab.active .count { color: var(--accent); }
  .foot { margin-top: auto; padding: 0 10px 4px; color: var(--muted); font-size: 11px; line-height: 1.6; }
  .copy { display: block; width: calc(100% + 8px); margin: 0 -4px 10px; padding: 6px 6px; box-sizing: border-box;
          white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
          border: 1px solid var(--line); border-radius: 7px; background: var(--stripe); color: var(--text);
          font: 500 12px -apple-system, BlinkMacSystemFont, system-ui, sans-serif; cursor: default; }
  .copy:hover { background: var(--hover); }
  .copy:active { background: var(--active-bg); }
  .copy.done { color: var(--ok); }
  .sheet { position: fixed; inset: 0; display: none; align-items: center; justify-content: center;
           background: rgba(0,0,0,0.25); }
  .sheet.open { display: flex; }
  .sheet .box { width: 78%; max-width: 620px; padding: 12px; border-radius: 10px; background: Canvas;
                box-shadow: 0 8px 30px rgba(0,0,0,0.25); }
  .sheet textarea { width: 100%; height: 220px; box-sizing: border-box; resize: none; padding: 8px;
                    border: 1px solid var(--line); border-radius: 6px; background: transparent; color: var(--text);
                    font: 11px ui-monospace, Menlo, monospace; }
  .sheet .row2 { display: flex; justify-content: space-between; align-items: center; margin-top: 8px;
                 color: var(--muted); font-size: 12px; }
  .status { display: flex; align-items: center; gap: 6px; }
  .status .spin { display: none; }
  .status.busy .spin { display: inline-block; }
  .list { flex: 1; overflow-y: auto; padding: 8px 14px; }
  .row { display: flex; align-items: center; gap: 10px; padding: 5px 8px; border-radius: 7px; }
  .row.alt { background: var(--stripe); }
  .row.hide { display: none; }
  .ic { width: 26px; height: 26px; flex: none; }
  .ic img { width: 26px; height: 26px; display: block; }
  .glyph { width: 22px; height: 22px; margin: 2px; border-radius: 5px; background: var(--tile); display: grid;
           place-items: center; font: 600 9.5px ui-monospace, Menlo, monospace; color: var(--muted); }
  .glyph.color { color: #fff; }
  .name { flex: 1; font-weight: 500; }
  .ver { color: var(--muted); font-variant-numeric: tabular-nums; text-align: right; }
  .row.missing .ver { color: var(--bad); }
  .st { width: 16px; height: 16px; border-radius: 50%; flex: none; display: grid; place-items: center;
        color: #fff; font-size: 10px; font-weight: 700; box-sizing: border-box; }
  .st.success { background: var(--ok); }
  .st.fail { background: var(--bad); }
  .st.error { background: var(--warn); }
  .st.pending { background: var(--idle); }
  .st.wait, .spin { border: 2px solid var(--line); border-top-color: var(--accent);
                    border-radius: 50%; animation: spin 0.8s linear infinite; }
  .spin { width: 10px; height: 10px; box-sizing: border-box; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .st.wait, .spin { animation-duration: 4s; } }
</style>
</head>
<body>
<div class="app">
  <div class="side">
    <img class="logo" id="logo" alt="">
    <div class="tab active" data-tab="all" id="t-all" role="button" tabindex="0">All <span class="count" id="c-all"></span></div>
    <div class="tab" data-tab="apps" id="t-apps" role="button" tabindex="0">Applications <span class="count" id="c-apps"></span></div>
    <div class="tab" data-tab="dev" id="t-dev" role="button" tabindex="0">Dev Tools <span class="count" id="c-dev"></span></div>
    <div class="foot">
      <button class="copy" id="copy" type="button">Copy Summary for IT</button>
      <div class="status" id="foot"><span class="spin"></span><span id="foot-text"></span></div>
      <div id="tag"></div>
    </div>
  </div>
  <div class="list" id="list"><div id="rows"></div></div>
</div>
<div class="sheet" id="sheet">
  <div class="box">
    <textarea id="sheet-text" readonly></textarea>
    <div class="row2"><span>Press Command C to copy, then paste it into a message to IT.</span>
      <button class="copy" id="sheet-close" type="button" style="width:auto;margin:0">Close</button></div>
  </div>
</div>
HTML

IFS= read -r -d '' WEB_TAIL <<'HTML'
<script>
(function () {
  var cfg = window.STACK_CONFIG || {};
  var list = document.getElementById("list"), box = document.getElementById("rows");
  var els = {}, seq = null, failures = 0, state = { tab: "all", scroll: 0 };

  // The selected filter and scroll position live after the # in the address,
  // so they survive the rare full reload.
  var m = /^#(all|apps|dev)\/(\d+)$/.exec(location.hash);
  if (m) { state.tab = m[1]; state.scroll = +m[2]; }
  function save() {
    var h = "#" + state.tab + "/" + Math.round(list.scrollTop);
    try { history.replaceState(null, "", h); }
    catch (e) { try { location.replace(h); } catch (e2) {} }
  }

  var logo = document.getElementById("logo");
  if (cfg.logo) { logo.src = cfg.logo; } else { logo.style.display = "none"; }
  document.getElementById("tag").textContent = cfg.version || "";

  var GLYPHS = { clt: "</>", rosetta: "x86" };
  var MARKS = { success: "\u2713", fail: "\u2715", error: "!", pending: "\u2026", wait: "" };
  function tile(r) {
    var t = document.createElement("span");
    t.className = "glyph";
    t.textContent = r.tile || GLYPHS[r.kind] || (r.kind === "app" ? r.name.charAt(0) : ">_");
    if (r.color) { t.style.background = r.color; t.classList.add("color"); }
    return t;
  }
  function setIcon(el, r) {
    var holder = el.querySelector(".ic");
    if (el.dataset.icon === r.icon && holder.firstChild) return;
    el.dataset.icon = r.icon;
    holder.textContent = "";
    if (!r.icon) { holder.appendChild(tile(r)); return; }
    var img = document.createElement("img");
    img.alt = "";
    img.onerror = function () { holder.textContent = ""; holder.appendChild(tile(r)); };
    img.src = r.icon;
    holder.appendChild(img);
  }
  function makeRow(r) {
    var row = document.createElement("div");
    row.className = "row";
    row.dataset.section = r.section;
    row.innerHTML = '<span class="ic"></span><span class="name"></span><span class="ver"></span><span class="st"></span>';
    row.querySelector(".name").textContent = r.name;
    return row;
  }
  function update(el, r) {
    setIcon(el, r);
    el.querySelector(".ver").textContent = r.text;
    var st = el.querySelector(".st");
    st.className = "st " + r.status;
    st.textContent = MARKS[r.status] || "";
    el.classList.toggle("missing", r.status === "fail");
  }
  function counts(rows) {
    ["all", "apps", "dev"].forEach(function (k) {
      var mine = rows.filter(function (r) { return k === "all" || r.section === k; });
      var ok = mine.filter(function (r) { return r.status === "success"; }).length;
      document.getElementById("c-" + k).textContent =
        ok === mine.length ? String(ok) : ok + " of " + mine.length;
      document.getElementById("t-" + k).style.display = mine.length ? "" : "none";
    });
  }
  function foot(data) {
    document.getElementById("foot").classList.toggle("busy", !!data.checking);
    document.getElementById("foot-text").textContent = data.checking ? "Checking now\u2026"
      : (data.checked ? "Last checked " + data.checked : "Checking\u2026");
  }
  function show(tab) {
    state.tab = tab;
    document.querySelectorAll(".tab").forEach(function (t) {
      t.classList.toggle("active", t.dataset.tab === tab);
      t.setAttribute("aria-pressed", t.dataset.tab === tab);
    });
    var n = 0;
    Array.prototype.forEach.call(box.children, function (row) {
      var on = tab === "all" || row.dataset.section === tab;
      row.classList.toggle("hide", !on);
      if (on) { row.classList.toggle("alt", n % 2 === 1); n++; }
    });
    save();
  }
  // Copy Summary for IT runs here in the page, so the window stays open.
  // The script puts the current summary text in every data update.
  var summary = "", copyBtn = document.getElementById("copy"), resetLabel = null;
  function copyQuietly(text) {
    var ta = document.createElement("textarea"), ok = false;
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed"; ta.style.top = "0"; ta.style.left = "0"; ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.focus(); ta.select();
    try { ok = document.execCommand("copy"); } catch (e) { ok = false; }
    ta.remove();
    return ok;
  }
  function copied() {
    copyBtn.textContent = "Copied \u2713";
    copyBtn.classList.add("done");
    clearTimeout(resetLabel);
    resetLabel = setTimeout(function () {
      copyBtn.textContent = "Copy Summary for IT";
      copyBtn.classList.remove("done");
    }, 2000);
  }
  function copyByHand() {
    var sheet = document.getElementById("sheet"), ta = document.getElementById("sheet-text");
    ta.value = summary;
    sheet.classList.add("open");
    ta.focus(); ta.select();
  }
  copyBtn.addEventListener("click", function () {
    if (!summary) return;
    if (copyQuietly(summary)) { copied(); return; }
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(summary).then(copied, copyByHand);
    } else {
      copyByHand();
    }
  });
  document.getElementById("sheet-close").addEventListener("click", function () {
    document.getElementById("sheet").classList.remove("open");
  });

  function render(data) {
    if (!data || !data.rows || data.seq === seq) return;
    seq = data.seq;
    if (data.summary) summary = data.summary;
    data.rows.forEach(function (r) {
      var el = els[r.id];
      if (!el) { el = makeRow(r); els[r.id] = el; box.appendChild(el); }
      update(el, r);
    });
    counts(data.rows);
    foot(data);
    show(state.tab);
  }
  window.stackUpdate = render;

  document.querySelectorAll(".tab").forEach(function (t) {
    function pick() { list.scrollTop = 0; show(t.dataset.tab); }
    t.addEventListener("click", pick);
    t.addEventListener("keydown", function (e) {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); pick(); }
    });
  });
  var pending = false;
  list.addEventListener("scroll", function () {
    if (pending) return;
    pending = true;
    requestAnimationFrame(function () { pending = false; save(); });
  });

  render(window.STACK_INITIAL);
  list.scrollTop = state.scroll;

  // New results arrive in data.js, which the script rewrites after every
  // check. Loading it as a script updates the rows in place, so nothing
  // reloads or flickers. If it can't be loaded three times running, fall back
  // to reloading the page, which the script keeps current as well.
  function poll() {
    var s = document.createElement("script");
    s.src = "data.js?v=" + Date.now();
    s.onload = function () { failures = 0; s.remove(); later(); };
    s.onerror = function () {
      s.remove();
      if (++failures >= 3) { save(); location.reload(); } else { later(); }
    };
    document.head.appendChild(s);
  }
  function later() { setTimeout(poll, cfg.poll || 2000); }
  later();
})();
</script>
</body>
</html>
HTML

###############################################################################
# Helpers
###############################################################################
log_msg() {
  local stamp
  strftime -s stamp '%Y-%m-%d %H:%M:%S' "$EPOCHSECONDS"
  (( QUIET )) || print -r -- "${stamp} $*"
  { print -r -- "${stamp} $*" >> "$LOG_FILE" } 2>/dev/null
}

trim() {
  emulate -L zsh
  setopt extended_glob
  REPLY="${${1##[[:space:]]#}%%[[:space:]]#}"
}

json_str() {
  local s="$1" nl=$'\n' cr=$'\r' tab=$'\t'
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$nl/\\n}
  s=${s//$cr/}
  s=${s//$tab/ }
  s=${s//'</'/'<\/'}        # the page's first results sit inside a script tag
  REPLY="\"${s}\""
}

json_kv() {
  json_str "$2"
  print -r -- "  \"$1\": ${REPLY},"
}

# Same as json_kv, for the last key in an object, which takes no comma.
json_kv_last() {
  json_str "$2"
  print -r -- "  \"$1\": ${REPLY}"
}

dialog_cmd() {
  print -r -- "$*" >> "$CMD_FILE"
}

dialog_alive() {
  [[ -n "$DIALOG_PID" ]] && kill -0 "$DIALOG_PID" 2>/dev/null
}

# run_with_timeout <seconds> <outfile> <command...>   returns 124 on timeout
run_with_timeout() {
  local secs=$1 outfile=$2 pid ticks=0
  shift 2
  "$@" >"$outfile" 2>/dev/null </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if (( ticks >= secs * 10 )); then
      kill -TERM "$pid" 2>/dev/null
      sleep 1
      kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.1
    (( ticks++ ))
  done
  wait "$pid"
}


###############################################################################
# User and environment
###############################################################################
# Finds the person logged in at the Mac. Returns 1 when no one is, and 2 when
# the script is running as someone else who isn't root.
resolve_user() {
  CONSOLE_USER=$(/usr/sbin/scutil <<< "show State:/Users/ConsoleUser" | /usr/bin/awk '/Name :/ && ! /loginwindow/ { print $3 }')
  if [[ -z "$CONSOLE_USER" || "$CONSOLE_USER" == (root|_mbsetupuser|loginwindow) ]]; then
    return 1
  fi
  USER_UID=$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null)
  USER_HOME=$(/usr/bin/dscacheutil -q user -a name "$CONSOLE_USER" 2>/dev/null | /usr/bin/sed -n 's/^dir: //p' | /usr/bin/head -n 1)
  [[ -d "$USER_HOME" ]] || USER_HOME="/Users/${CONSOLE_USER}"
  USER_SHELL=$(/usr/bin/dscacheutil -q user -a name "$CONSOLE_USER" 2>/dev/null | /usr/bin/sed -n 's/^shell: //p' | /usr/bin/head -n 1)
  if [[ ! -x "$USER_SHELL" || "$USER_SHELL" == *(false|nologin) ]]; then
    USER_SHELL="/bin/zsh"
  fi
  USER_FULLNAME=$(/usr/bin/id -F "$CONSOLE_USER" 2>/dev/null)
  SUMMARY_LOGIN="$CONSOLE_USER"

  # As root, switch to the person with sudo. When they started the script
  # themselves there is nobody to switch to, just an environment to clear out,
  # so the checks start from the same place a new Terminal window does.
  if (( EUID == 0 )); then
    AS_USER=(/usr/bin/sudo -n -u "$CONSOLE_USER" -H)
  elif [[ "$EUID" == "$USER_UID" ]]; then
    AS_USER=(/usr/bin/env -i "HOME=${USER_HOME}" "USER=${CONSOLE_USER}" "LOGNAME=${CONSOLE_USER}"
      "SHELL=${USER_SHELL}" "PATH=/usr/bin:/bin:/usr/sbin:/sbin")
  else
    return 2
  fi
  return 0
}

# Stops with a reason when there is no one to show the window to.
require_user() {
  resolve_user
  case $? in
    1)
      log_msg "No one is logged in at the console, nothing to show"
      exit "${1:-0}"
      ;;
    2)
      log_msg "${CONSOLE_USER} is logged in, but this is running as $(/usr/bin/id -un). Run it as ${CONSOLE_USER}, or with sudo."
      exit 1
      ;;
  esac
}

fallback_path() {
  local p
  p=$(/usr/libexec/path_helper -s 2>/dev/null | /usr/bin/sed -n 's/^PATH="\([^"]*\)".*/\1/p')
  [[ -n "$p" ]] || p="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  print -r -- "/opt/homebrew/bin:/opt/homebrew/sbin:${USER_HOME}/.local/bin:${p}"
}

# Starts the person's login shell as them and keeps its environment, so the
# CLI checks see the same PATH a new Terminal window would.
capture_user_env() {
  local out line name state=0
  local -a lines
  (( DEMO )) && { ENV_SOURCE="shell"; return 0; }
  USER_ENV=()
  USER_PATH=""
  USER_NVM_DIR=""

  out=$(/usr/bin/mktemp "${WORK_DIR}/env.XXXXXX") || return 1
  run_with_timeout "$SHELL_TIMEOUT" "$out" \
    "${AS_USER[@]}" /usr/bin/env TERM=xterm-256color \
    "$USER_SHELL" -l -i -c "$ENV_PROBE"

  while IFS= read -r line; do
    if [[ "$line" == "__STACK_ENV_BEGIN__" ]]; then
      state=1
      lines=()
    elif [[ "$line" == "__STACK_ENV_END__" ]]; then
      (( state == 1 )) && state=2
      break
    elif (( state == 1 )); then
      lines+=("$line")
    fi
  done < "$out"
  /bin/rm -f "$out"

  if (( state == 2 )); then
    for line in "${lines[@]}"; do
      name="${line%%=*}"
      [[ "$line" == *=* && "$name" =~ '^[A-Za-z_][A-Za-z0-9_]*$' ]] || continue
      case "$name" in
        PWD|OLDPWD|SHLVL|_|TERM|PS1|PS2|PS3|PS4|PROMPT|RPROMPT|RPS1|PROMPT_COMMAND) continue ;;
      esac
      USER_ENV+=("$line")
      case "$name" in
        PATH)    USER_PATH="${line#PATH=}" ;;
        NVM_DIR) USER_NVM_DIR="${line#NVM_DIR=}" ;;
      esac
    done
  fi

  if [[ -n "$USER_PATH" ]]; then
    ENV_SOURCE="shell"
  else
    ENV_SOURCE="fallback"
    USER_PATH=$(fallback_path)
    USER_ENV=("HOME=${USER_HOME}" "USER=${CONSOLE_USER}" "LOGNAME=${CONSOLE_USER}" "SHELL=${USER_SHELL}" "PATH=${USER_PATH}")
    log_msg "Could not read the shell environment for ${CONSOLE_USER}, using a default PATH"
  fi
}

# Developer tools are present when the selected developer folder has git in it.
refresh_devdir() {
  local d
  d=$(/usr/bin/xcode-select -p 2>/dev/null)
  if [[ -n "$d" && -x "${d}/usr/bin/git" ]]; then
    DEV_OK=1
  else
    DEV_OK=0
  fi
}

###############################################################################
# Checks
###############################################################################
# demo_result <row>   fills in a row from DEMO_RESULTS instead of checking it
demo_result() {
  local i=$1 v
  v="${DEMO_RESULTS[${CAT_NAME[$i]}]:-1.0}"
  if [[ "$v" == "later "* ]]; then
    if (( EPOCHSECONDS - DEMO_STARTED >= 20 )); then v="${v#later }"; else v="missing"; fi
  fi
  if [[ "$v" == "missing" ]]; then
    R_STATUS="fail"; R_TEXT="Not installed"; R_PATH=""
    return 0
  fi
  R_STATUS="success"; R_TEXT="$v"
  case "${CAT_KIND[$i]}" in
    app)      R_PATH="${CAT_TARGET[$i]%%;*}" ;;
    cli|node) R_PATH="/opt/homebrew/bin/${CAT_TARGET[$i]}" ;;
    clt)      R_PATH="/Library/Developer/CommandLineTools" ;;
    *)        R_PATH="" ;;
  esac
}

# app_path_for <candidates> [bundle id]   sets APP_FOUND to the first match
app_path_for() {
  local want="$2" candidate p id
  local -a tries
  APP_FOUND=""
  for candidate in "${(@s:;:)1}"; do
    [[ -n "$candidate" ]] || continue
    tries=("$candidate")
    [[ "$candidate" == /Applications/* ]] && tries+=("${USER_HOME}${candidate}")
    for p in "${tries[@]}"; do
      [[ -d "$p" ]] || continue
      if [[ -n "$want" ]]; then
        id=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "${p}/Contents/Info.plist" 2>/dev/null)
        [[ "$id" == "$want" ]] || continue
      fi
      APP_FOUND="$p"
      return 0
    done
  done
  return 1
}

# probe_app <candidates> [bundle id]
probe_app() {
  local plist
  app_path_for "$1" "$2" || return 3
  R_PATH="$APP_FOUND"
  plist="${APP_FOUND}/Contents/Info.plist"
  R_VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$plist" 2>/dev/null)
  [[ -n "$R_VERSION" ]] || R_VERSION=$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$plist" 2>/dev/null)
  [[ -n "$R_VERSION" ]] || R_VERSION="Installed"
  return 0
}

probe_nvm() {
  local dir="${USER_NVM_DIR:-${USER_HOME}/.nvm}" v=""
  (( DEMO )) && { R_VERSION="$DEMO_NVM"; return 0; }
  [[ -s "${dir}/nvm.sh" ]] || return 3
  R_PATH="$dir"
  if [[ -f "${dir}/package.json" ]]; then
    v=$(/usr/bin/sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${dir}/package.json" | /usr/bin/head -n 1)
  fi
  if [[ -z "$v" ]]; then
    v=$(/usr/bin/grep -m 1 -oE "nvm_echo '[0-9]+\.[0-9]+\.[0-9]+'" "${dir}/nvm.sh" | /usr/bin/grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
  fi
  R_VERSION="${v:-Installed}"
  # Installed, but the user's shell never loads it, so Terminal has no nvm.
  if [[ "$ENV_SOURCE" == "shell" && -z "$USER_NVM_DIR" ]]; then
    return 6
  fi
  return 0
}

probe_clt() {
  local v devdir app
  if [[ -x /Library/Developer/CommandLineTools/usr/bin/git ]]; then
    R_PATH="/Library/Developer/CommandLineTools"
    v=$(/usr/sbin/pkgutil --pkg-info=com.apple.pkg.CLTools_Executables 2>/dev/null | /usr/bin/awk '/^version:/ { print $2 }')
    [[ "$v" =~ '^[0-9]+(\.[0-9]+)?(\.[0-9]+)?' ]] && v="$MATCH"
    R_VERSION="${v:-Installed}"
    return 0
  fi
  devdir=$(/usr/bin/xcode-select -p 2>/dev/null)
  if [[ "$devdir" == *.app/Contents/Developer && -x "${devdir}/usr/bin/git" ]]; then
    app="${devdir%/Contents/Developer}"
    R_PATH="$app"
    v=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "${app}/Contents/Info.plist" 2>/dev/null)
    R_VERSION="Xcode ${v:-installed}"
    return 0
  fi
  return 3
}

probe_rosetta() {
  if [[ "$(/usr/bin/uname -m)" != "arm64" ]]; then
    R_VERSION="Not needed"
    return 0
  fi
  if [[ -f /Library/Apple/usr/libexec/oah/libRosettaRuntime ]] || /usr/bin/pgrep -q oahd; then
    R_PATH="/Library/Apple/usr/libexec/oah"
    # The Rosetta receipt only carries a build stamp, which means nothing to
    # anyone reading the window, so the row just says Installed.
    R_VERSION="Installed"
    return 0
  fi
  return 3
}

# Checks one row that is not a cli row. Sets R_STATUS, R_TEXT, R_PATH.
check_local() {
  local i=$1 rc
  R_PATH=""
  R_VERSION=""
  (( DEMO )) && { demo_result "$i"; return 0; }
  case "${CAT_KIND[$i]}" in
    app)     probe_app "${CAT_TARGET[$i]}" "${CAT_ARGS[$i]}"; rc=$? ;;
    nvm)     probe_nvm; rc=$? ;;
    clt)     probe_clt; rc=$? ;;
    rosetta) probe_rosetta; rc=$? ;;
    *)       rc=99 ;;
  esac
  case $rc in
    0) R_STATUS="success"; R_TEXT="$R_VERSION" ;;
    3) R_STATUS="fail";    R_TEXT="Not installed"; R_PATH="" ;;
    6) R_STATUS="fail";    R_TEXT="Not loaded in Terminal" ;;
    *) R_STATUS="error";   R_TEXT="Could not check" ;;
  esac
}

# Turns one line of CLI_PROBE output into R_STATUS, R_TEXT, R_PATH.
interpret_cli() {
  local rc=$1 p=$2 v=$3
  R_PATH="$p"
  case "$rc" in
    0)   R_STATUS="success"; R_TEXT="${v:-Installed}" ;;
    3)   R_STATUS="fail";    R_TEXT="Not installed"; R_PATH="" ;;
    4)   R_STATUS="fail";    R_TEXT="Needs Command Line Tools" ;;
    124) R_STATUS="error";   R_TEXT="Check timed out" ;;
    *)   R_STATUS="error";   R_TEXT="Could not check" ;;
  esac
}

# Node.js and nvm share one row. Node comes from the terminal PATH and nvm
# from the user's shell, and the row only counts as installed with both.
combine_node() {
  local node_text="$R_TEXT" node_path="$R_PATH" rc
  [[ "$R_STATUS" == "success" ]] || return 0
  probe_nvm
  rc=$?
  case $rc in
    0) R_STATUS="success"; R_TEXT="Node ${node_text} · nvm ${R_VERSION}" ;;
    6) R_STATUS="fail";    R_TEXT="Node ${node_text} · nvm not loaded" ;;
    *) R_STATUS="fail";    R_TEXT="Node ${node_text} · nvm missing" ;;
  esac
  R_PATH="$node_path"
}

# Streams CLI_PROBE results for the given rows, one line per row.
run_cli_batch() {
  local i
  local -a args
  if (( DEMO )); then
    for i in "$@"; do
      demo_result "$i"
      if [[ "$R_STATUS" == "success" ]]; then
        print -r -- "${i}${US}0${US}${R_PATH}${US}${R_TEXT}"
      else
        print -r -- "${i}${US}3${US}${US}"
      fi
    done
    return 0
  fi
  for i in "$@"; do
    args+=("$i" "${CAT_TARGET[$i]}" "${CAT_ARGS[$i]:---version}")
  done
  (( ${#args} )) || return 0
  "${AS_USER[@]}" /usr/bin/env -i "${USER_ENV[@]}" \
    TERM=dumb LANG=en_US.UTF-8 \
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1 \
    COREPACK_ENABLE_NETWORK=0 NO_UPDATE_NOTIFIER=1 \
    /bin/zsh --no-rcs -c "$CLI_PROBE" cliprobe "$DEV_OK" "$PROBE_TIMEOUT" "${args[@]}" 2>/dev/null
}

# Rechecks a single row from scratch. Used after a reinstall.
recheck_row() {
  local i=$1 line idx rc p v
  refresh_devdir
  if [[ "${CAT_KIND[$i]}" == (cli|node) ]]; then
    capture_user_env
    line=$(run_cli_batch "$i")
    IFS="$US" read -r idx rc p v <<< "$line"
    interpret_cli "$rc" "$p" "$v"
    [[ "${CAT_KIND[$i]}" == "node" ]] && combine_node
  else
    [[ "${CAT_KIND[$i]}" == "nvm" ]] && capture_user_env
    check_local "$i"
  fi
}

###############################################################################
# Rows and state
###############################################################################
load_catalog() {
  local entry kind name target fix vargs icon part
  local -a f parts
  for entry in "${CATALOG[@]}"; do
    f=("${(@s:|:)entry}")
    trim "${f[1]}"; kind="$REPLY"
    trim "${f[2]}"; name="$REPLY"
    trim "${f[3]}"; target="$REPLY"
    trim "${f[4]}"; fix="$REPLY"
    trim "${f[5]}"; vargs="$REPLY"
    trim "${f[6]}"; icon="$REPLY"
    [[ -n "$kind" && -n "$name" ]] || continue
    case "$kind" in
      app)
        if [[ -z "$target" ]]; then
          log_msg "Skipping ${name}: no app path in the catalog"
          continue
        fi
        parts=()
        for part in "${(@s:;:)target}"; do
          trim "$part"
          [[ -n "$REPLY" ]] && parts+=("$REPLY")
        done
        target="${(j:;:)parts}"
        ;;
      cli)
        if [[ -z "$target" ]]; then
          log_msg "Skipping ${name}: no command in the catalog"
          continue
        fi
        ;;
      node)
        [[ -n "$target" ]] || target="node"
        ;;
      nvm|clt|rosetta)
        ;;
      *)
        log_msg "Skipping ${name}: unknown kind ${kind}"
        continue
        ;;
    esac
    CAT_KIND+=("$kind")
    CAT_NAME+=("$name")
    CAT_TARGET+=("$target")
    CAT_FIX+=("$fix")
    CAT_ARGS+=("$vargs")
    CAT_ICON+=("$icon")
    if [[ "$kind" == "app" ]]; then
      CAT_SECTION+=("apps")
    else
      CAT_SECTION+=("dev")
    fi
  done
}

# Puts the rows in display order: Applications alphabetically, then Dev Tools
# in catalog order, which carries their Self Service numbering.
build_layout() {
  local LC_ALL=C i entry
  local -a pairs
  DISPLAY_ORDER=()
  # Applications alphabetically. LC_ALL=C plus the case insensitive sort gives
  # the same order on every Mac, whatever its language settings.
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    [[ "${CAT_SECTION[$i]}" == "apps" ]] && pairs+=("${CAT_NAME[$i]}${US}${i}")
  done
  for entry in "${(@oi)pairs}"; do
    DISPLAY_ORDER+=("${entry##*${US}}")
  done
  # Dev Tools exactly as listed in the catalog.
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    [[ "${CAT_SECTION[$i]}" == "dev" ]] && DISPLAY_ORDER+=("$i")
  done
}

init_state() {
  local i
  STATE_STATUS=()
  STATE_TEXT=()
  STATE_PATH=()
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    STATE_STATUS[$i]="wait"
    STATE_TEXT[$i]="Checking…"
    STATE_PATH[$i]=""
  done
}

# apply_result <row> [force]   records R_STATUS and R_TEXT for a row and marks
# the page data as changed when anything differs.
apply_result() {
  local i=$1 force=${2:-0}
  if [[ -n "${REQUESTED[$i]}" ]]; then
    if [[ "$R_STATUS" == "fail" ]]; then
      R_STATUS="pending"
      R_TEXT="Requested from Jamf"
    elif [[ "$R_STATUS" == "success" ]]; then
      unset "REQUESTED[$i]"
      REQUESTED_DIRTY=1
    fi
  fi
  # An app that just showed up gets its icon now.
  if [[ "${CAT_KIND[$i]}" == "app" && "$R_STATUS" == "success" && -n "$R_PATH" ]]; then
    ensure_app_icon "$i" "$R_PATH"
  fi
  if (( force )) || [[ "$R_STATUS" != "${STATE_STATUS[$i]}" || "$R_TEXT" != "${STATE_TEXT[$i]}" ]]; then
    if (( ! FIRST_PASS )) && [[ "${STATE_STATUS[$i]}" != "wait" && "$R_TEXT" != "${STATE_TEXT[$i]}" ]]; then
      log_msg "${CAT_NAME[$i]} changed from ${STATE_TEXT[$i]} to ${R_TEXT}"
    fi
    STATE_STATUS[$i]="$R_STATUS"
    STATE_TEXT[$i]="$R_TEXT"
    WEB_DIRTY=1
  fi
  STATE_PATH[$i]="$R_PATH"
}

write_state() {
  local i tmp
  tmp=$(/usr/bin/mktemp "${WORK_DIR}/state.XXXXXX") || return 1
  {
    print -r -- "#meta${US}${LAST_CHECK_EPOCH}${US}${ENV_SOURCE}"
    for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
      print -r -- "${i}${US}${STATE_STATUS[$i]}${US}${STATE_TEXT[$i]}${US}${STATE_PATH[$i]}"
    done
  } > "$tmp"
  /bin/mv -f "$tmp" "$STATE_FILE"
}

read_state() {
  local i st tx pa
  [[ -f "$STATE_FILE" ]] || return 1
  while IFS="$US" read -r i st tx pa; do
    if [[ "$i" == "#meta" ]]; then
      LAST_CHECK_EPOCH="$st"
      ENV_SOURCE="$tx"
      continue
    fi
    [[ "$i" == <-> ]] || continue
    STATE_STATUS[$i]="$st"
    STATE_TEXT[$i]="$tx"
    STATE_PATH[$i]="$pa"
  done < "$STATE_FILE"
}

write_requested() {
  local tmp
  tmp=$(/usr/bin/mktemp "${WORK_DIR}/requested.XXXXXX") || return 1
  print -rl -- "${(@k)REQUESTED}" > "$tmp"
  /bin/mv -f "$tmp" "$REQUESTED_FILE"
}

read_requested() {
  local key
  REQUESTED=()
  [[ -f "$REQUESTED_FILE" ]] || return 0
  while IFS= read -r key; do
    [[ "$key" == <-> ]] && REQUESTED[$key]=1
  done < "$REQUESTED_FILE"
}

# One full pass with no window. Used by --status, and by Copy Summary if it is
# clicked before the first background pass has finished.
check_all_sync() {
  local i idx rc p v
  local -a cli_rows
  capture_user_env
  refresh_devdir
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    if [[ "${CAT_KIND[$i]}" == (cli|node) ]]; then
      cli_rows+=("$i")
      continue
    fi
    check_local "$i"
    record_sync "$i"
  done
  while IFS="$US" read -r idx rc p v; do
    [[ "$idx" == <-> ]] || continue
    interpret_cli "$rc" "$p" "$v"
    [[ "${CAT_KIND[$idx]}" == "node" ]] && combine_node
    record_sync "$idx"
  done < <(run_cli_batch "${cli_rows[@]}")
  LAST_CHECK_EPOCH=$EPOCHSECONDS
}

record_sync() {
  local i=$1
  if [[ "$R_STATUS" == "fail" && -n "${REQUESTED[$i]}" ]]; then
    R_STATUS="pending"
    R_TEXT="Requested from Jamf"
  fi
  STATE_STATUS[$i]="$R_STATUS"
  STATE_TEXT[$i]="$R_TEXT"
  STATE_PATH[$i]="$R_PATH"
}

log_results() {
  local i
  for i in "${DISPLAY_ORDER[@]}"; do
    log_msg "  ${CAT_NAME[$i]}: ${STATE_TEXT[$i]}${STATE_PATH[$i]:+ at ${STATE_PATH[$i]}}"
  done
}

build_main_json() {
  local notice="$1" i fixable=0 msg
  if (( REINSTALL_ENABLED )); then
    msg="Everything IT set up on this Mac, checked live. A red X means something is missing, and Reinstall Missing can put it back. This window checks again every ${RECHECK_SECONDS} seconds while it stays open."
  else
    msg="Everything IT set up on this Mac, checked live. A red X means something is missing. This window checks again every ${RECHECK_SECONDS} seconds while it stays open."
  fi
  [[ -n "$SUPPORT_LINE" ]] && msg+=$'\n\n'"${SUPPORT_LINE}"
  [[ -n "$notice" ]] && msg+=$'\n\n'"${notice}"
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    [[ "${STATE_STATUS[$i]}" == "fail" && -n "${CAT_FIX[$i]}" ]] && (( fixable++ ))
  done
  BUTTON2_ENABLED=$(( fixable > 0 ? 1 : 0 ))
  {
    print -r -- "{"
    print_window_keys "$msg"
    if (( REINSTALL_ENABLED )); then
      json_kv button2text "Reinstall Missing"
      (( BUTTON2_ENABLED )) || json_kv button2disabled "true"
    fi
    json_kv_last button1text "Done"
    print -r -- "}"
  } > "$JSON_FILE"
}

# Keys both windows share: title, message, size, and the page.
print_window_keys() {
  json_kv title "$WINDOW_TITLE"
  json_kv message "$1"
  json_kv messagefont "$MESSAGE_FONT"
  json_kv webcontent "file://${WEB_DIR}/index.html"
  print -r -- '  "hideicon": true,'
  json_kv width "$WINDOW_WIDTH"
  json_kv height "$WINDOW_HEIGHT"
  print -r -- '  "moveable": true,'
  # With Reinstall Missing on, Return and Esc need Command Shift, so a stray
  # Esc can't start a reinstall.
  (( REINSTALL_ENABLED )) && json_kv hidedefaultkeyboardaction "true"
  return 0
}

build_repair_json() {
  local steps=$1
  {
    print -r -- "{"
    print_window_keys "Reinstalling what is missing. You can keep working while this runs, and each row updates as it finishes."
    json_kv button1text "Please Wait"
    json_kv button1disabled "true"
    json_kv progress "$steps"
    print -r -- '  "progresstext": "Starting…"'
    print -r -- "}"
  } > "$JSON_FILE"
}

# The swiftDialog 3 launcher at /usr/local/bin/dialog runs Dialog as the
# logged in user even when it's called as root. That user has to be able to
# read the JSON and write the command file, which Dialog clears as it starts.
# The folder is root owned, so the user can't swap either file for a link.
# copy_image <source> <dest>   copies a local image or app icon where the page can read it
copy_image() {
  local src="$1" dest="$2" name
  if [[ "$src" == *.app && -d "$src" ]]; then
    name=$(/usr/bin/defaults read "${src}/Contents/Info" CFBundleIconFile 2>/dev/null)
    [[ -n "$name" ]] || return 1
    [[ "$name" == *.icns ]] || name="${name}.icns"
    /usr/bin/sips -s format png -Z 128 "${src}/Contents/Resources/${name}" --out "$dest" >/dev/null 2>&1 || return 1
  elif [[ -f "$src" ]]; then
    /bin/cp "$src" "$dest" 2>/dev/null || return 1
  else
    return 1
  fi
  [[ -s "$dest" ]] || return 1
  /bin/chmod 644 "$dest"
}

# ensure_app_icon <row> <app path>   turns an installed app's own icon into a
# PNG for its row, once. Apps that ship no .icns file get a text tile instead.
ensure_app_icon() {
  local i=$1 app=$2 dest="${WEB_DIR}/images/row${1}.png"
  [[ -s "$dest" || -e "${dest}.none" ]] && return 0
  copy_image "$app" "$dest" || : > "${dest}.none"
}

# Builds the folder the window's page is served from: the logo, an icon for
# every installed app, and any catalog icons. Dialog runs as the logged in
# user, so they can read everything in here. When root started the script the
# folder is root owned, so they can't change it.
web_setup() {
  local i src logo
  local -a pids
  WEB_DIR="${WORK_DIR}/web"
  /bin/mkdir -p "${WEB_DIR}/images"
  /bin/chmod 755 "$WEB_DIR" "${WEB_DIR}/images"

  # Brand colors go into the page once, since they don't change while it's open.
  [[ "$ACCENT_LIGHT" =~ '^#[0-9A-Fa-f]{3,8}$' ]] || ACCENT_LIGHT="#0a66d0"
  [[ "$ACCENT_DARK" =~ '^#[0-9A-Fa-f]{3,8}$' ]] || ACCENT_DARK="#6cb2ff"
  WEB_HEAD=${WEB_HEAD//__ACCENT_LIGHT__/$ACCENT_LIGHT}
  WEB_HEAD=${WEB_HEAD//__ACCENT_DARK__/$ACCENT_DARK}

  # Sidebar logo: WINDOW_ICON first, then the one in LOGO_SVG.
  LOGO_REL=""
  logo="images/logo.png"
  [[ "${WINDOW_ICON:l}" == *.svg(|\?*) ]] && logo="images/logo.svg"
  case "$WINDOW_ICON" in
    http://*|https://*)
      download_image "$WINDOW_ICON" "${WEB_DIR}/${logo}" && LOGO_REL="$logo"
      ;;
    /*)
      copy_image "$WINDOW_ICON" "${WEB_DIR}/${logo}" && LOGO_REL="$logo"
      ;;
    "")
      if [[ -n "$LOGO_SVG" ]]; then
        LOGO_REL="images/logo.svg"
        print -r -- "$LOGO_SVG" > "${WEB_DIR}/${LOGO_REL}"
        /bin/chmod 644 "${WEB_DIR}/${LOGO_REL}"
      fi
      ;;
  esac
  [[ -z "$WINDOW_ICON" || -n "$LOGO_REL" ]] || log_msg "Could not use ${WINDOW_ICON} as the logo, showing none"

  # Catalog icons: URLs download in parallel, local images and apps are copied.
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    src="${CAT_ICON[$i]}"
    case "$src" in
      ""|tile:*)         # the page draws tiles itself
        ;;
      http://*|https://*)
        download_image "$src" "${WEB_DIR}/images/row${i}.png" &
        pids+=($!)
        ;;
      /*)
        copy_image "$src" "${WEB_DIR}/images/row${i}.png" \
          || log_msg "Icon for ${CAT_NAME[$i]} not usable at ${src}, using a text tile"
        ;;
      embedded:*)
        if [[ -n "${EMBEDDED_ICONS[${src#embedded:}]}" ]] \
          && print -rn -- "${EMBEDDED_ICONS[${src#embedded:}]}" | /usr/bin/base64 -D > "${WEB_DIR}/images/row${i}.png" 2>/dev/null \
          && [[ -s "${WEB_DIR}/images/row${i}.png" ]]; then
          /bin/chmod 644 "${WEB_DIR}/images/row${i}.png"
        else
          /bin/rm -f "${WEB_DIR}/images/row${i}.png"
          log_msg "Embedded icon ${src#embedded:} for ${CAT_NAME[$i]} is missing, using a text tile"
        fi
        ;;
      *)
        log_msg "Icon for ${CAT_NAME[$i]} is not a tile, file, or URL, using a gray tile"
        ;;
    esac
  done
  for i in "${pids[@]}"; do
    wait "$i" 2>/dev/null
  done
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    if [[ "${CAT_ICON[$i]}" == http* && ! -s "${WEB_DIR}/images/row${i}.png" ]]; then
      log_msg "Could not download the icon for ${CAT_NAME[$i]}, using a text tile"
    fi
  done

  # Apps already installed get their own icons.
  for (( i = 1; i <= ${#CAT_NAME[@]}; i++ )); do
    [[ "${CAT_KIND[$i]}" == "app" ]] || continue
    app_path_for "${CAT_TARGET[$i]}" "${CAT_ARGS[$i]}" && ensure_app_icon "$i" "$APP_FOUND"
  done
}

# web_data_json [checking]   sets REPLY to the JSON the page renders
web_data_json() {
  local checking=${1:-0} i t checked="" icon tile color out jn jt ji jl jc first=1
  if (( LAST_CHECK_EPOCH > 0 )); then
    strftime -s t '%I:%M %p' "$LAST_CHECK_EPOCH"
    checked="${t#0}"
  fi
  json_str "$checked"
  out="{\"seq\": \"${EPOCHREALTIME}\", \"checking\": $(( checking ? 1 : 0 )), \"checked\": ${REPLY}, \"rows\": ["
  for i in "${DISPLAY_ORDER[@]}"; do
    icon=""
    [[ -s "${WEB_DIR}/images/row${i}.png" ]] && icon="images/row${i}.png"
    json_str "${CAT_NAME[$i]}";   jn="$REPLY"
    json_str "${STATE_TEXT[$i]}"; jt="$REPLY"
    json_str "$icon";             ji="$REPLY"
    tile="" color=""
    if [[ "${CAT_ICON[$i]}" == tile:* ]]; then
      tile="${${CAT_ICON[$i]#tile:}%:*}"
      color="${CAT_ICON[$i]##*:}"
      [[ "$color" =~ '^#[0-9A-Fa-f]{3,8}$' ]] || color=""
    fi
    json_str "$tile";             jl="$REPLY"
    json_str "$color";            jc="$REPLY"
    (( first )) || out+=", "
    first=0
    out+="{\"id\": ${i}, \"section\": \"${CAT_SECTION[$i]}\", \"kind\": \"${CAT_KIND[$i]}\", \"name\": ${jn}, \"text\": ${jt}, \"status\": \"${STATE_STATUS[$i]}\", \"icon\": ${ji}, \"tile\": ${jl}, \"color\": ${jc}}"
  done
  json_str "$(build_summary)"
  out+="], \"summary\": ${REPLY}}"
  REPLY="$out"
}

# write_web_data [checking]   rewrites data.js, which the page loads every few
# seconds, and index.html, so even a full reload shows current results. Both
# are written to a temp file and moved, so the page never reads half a file.
write_web_data() {
  local data tmp
  [[ -n "$WEB_DIR" && -d "$WEB_DIR" ]] || return 0
  web_data_json "${1:-0}"
  data="$REPLY"

  tmp=$(/usr/bin/mktemp "${WEB_DIR}/data.XXXXXX") || return 1
  print -r -- "stackUpdate(${data});" > "$tmp"
  /bin/chmod 644 "$tmp"
  /bin/mv -f "$tmp" "${WEB_DIR}/data.js"

  local jlogo jver
  json_str "$LOGO_REL";                         jlogo="$REPLY"
  jver="${SCRIPT_NAME} ${SCRIPT_VERSION}"
  (( DEMO )) && jver+=", sample data"
  json_str "$jver";                             jver="$REPLY"
  tmp=$(/usr/bin/mktemp "${WEB_DIR}/index.XXXXXX") || return 1
  {
    print -r -- "$WEB_HEAD"
    print -r -- "<script>window.STACK_CONFIG = {\"logo\": ${jlogo}, \"version\": ${jver}, \"poll\": ${WEB_POLL_MS}}; window.STACK_INITIAL = ${data};</script>"
    print -r -- "$WEB_TAIL"
  } > "$tmp"
  /bin/chmod 644 "$tmp"
  /bin/mv -f "$tmp" "${WEB_DIR}/index.html"
  WEB_DIRTY=0
}

# download_image <url> <dest>   fetches an image and makes it readable
download_image() {
  local url="$1" dest="$2"
  if ! /usr/bin/curl -fsSL --max-time 8 -o "$dest" "$url" 2>/dev/null; then
    /bin/rm -f "$dest"
    return 1
  fi
  if [[ ! -s "$dest" || "$(/usr/bin/file -b --mime-type "$dest" 2>/dev/null)" != image/* ]]; then
    /bin/rm -f "$dest"
    return 1
  fi
  /bin/chmod 644 "$dest"
}

# Checks every row before the window opens, so it appears filled in rather
# than filling in on screen. Runs in the background while the images download,
# and gives up after PRECHECK_WAIT seconds, in which case the window opens
# anyway and the rest fills in live.
precheck_start() {
  PRECHECK_STARTED=$EPOCHSECONDS
  ( check_all_sync; write_state ) &
  PRECHECK_PID=$!
}

precheck_finish() {
  while kill -0 "$PRECHECK_PID" 2>/dev/null; do
    if (( EPOCHSECONDS - PRECHECK_STARTED >= PRECHECK_WAIT )); then
      kill -KILL "$PRECHECK_PID" 2>/dev/null
      wait "$PRECHECK_PID" 2>/dev/null
      log_msg "The first check took longer than ${PRECHECK_WAIT} seconds, opening the window and filling in live"
      return 1
    fi
    sleep 0.1
  done
  wait "$PRECHECK_PID"
  read_state || return 1
  log_msg "First check finished in $(( EPOCHSECONDS - PRECHECK_STARTED )) seconds:"
  log_results
  return 0
}

launch_dialog() {
  write_web_data
  : > "$CMD_FILE"
  /usr/sbin/chown "$CONSOLE_USER" "$CMD_FILE"
  /bin/chmod 600 "$CMD_FILE"
  /bin/chmod 644 "$JSON_FILE"
  "$DIALOG_BIN" --jsonfile "$JSON_FILE" --commandfile "$CMD_FILE" >>"$LOG_FILE" 2>&1 &
  DIALOG_PID=$!
}

# Runs in the background for the life of one window. Checks every row, writes
# the results where the page picks them up, sleeps, and repeats until the
# window closes or the time limit hits.
poller() {
  local fresh=$1 checks=0 i n=${#CAT_NAME[@]} fixable waited
  local button2_state=$BUTTON2_ENABLED idx rc p v
  local -a cli_rows env_rows
  FIRST_PASS=$(( fresh ? 0 : 1 ))
  for (( i = 1; i <= n; i++ )); do
    case "${CAT_KIND[$i]}" in
      cli|node) cli_rows+=("$i") ;;
      nvm)      env_rows+=("$i") ;;
    esac
  done

  # swiftDialog clears its command file as it starts, so give it a moment.
  sleep 1

  while dialog_alive; do
    # A window that opened with fresh results waits a full interval before
    # its first check, so nothing moves the moment it appears.
    if (( fresh )); then
      fresh=0
    else
      (( checks++ ))
      write_web_data 1     # shows "Checking now" in the sidebar

      # Apps and system components first. These take milliseconds.
      for (( i = 1; i <= n; i++ )); do
        [[ "${CAT_KIND[$i]}" == (cli|nvm|node) ]] && continue
        dialog_alive || return 0
        check_local "$i"
        apply_result "$i"
      done

      # Reading the user's shell runs their startup files, so do it on the
      # first check and every few after, not every time.
      if (( checks == 1 || checks % ENV_REFRESH_PASSES == 0 )); then
        capture_user_env
      fi
      refresh_devdir

      for i in "${env_rows[@]}"; do
        check_local "$i"
        apply_result "$i"
      done

      # Terminal tools come back one at a time as each version command returns.
      if (( ${#cli_rows} )); then
        while IFS="$US" read -r idx rc p v; do
          [[ "$idx" == <-> ]] || continue
          interpret_cli "$rc" "$p" "$v"
          [[ "${CAT_KIND[$idx]}" == "node" ]] && combine_node
          apply_result "$idx"
        done < <(run_cli_batch "${cli_rows[@]}")
      fi

      dialog_alive || return 0
      LAST_CHECK_EPOCH=$EPOCHSECONDS
      write_state
      write_web_data
      if (( REQUESTED_DIRTY )); then
        write_requested
        REQUESTED_DIRTY=0
      fi
      if (( FIRST_PASS )); then
        log_msg "First check finished:"
        log_results
        FIRST_PASS=0
      fi
    fi

    # Reinstall Missing, when it's on, is only clickable while something it
    # can fix is missing.
    if (( REINSTALL_ENABLED )); then
      fixable=0
      for (( i = 1; i <= n; i++ )); do
        [[ "${STATE_STATUS[$i]}" == "fail" && -n "${CAT_FIX[$i]}" ]] && (( fixable++ ))
      done
      if (( fixable > 0 && button2_state == 0 )); then
        dialog_cmd "button2: enable"
        button2_state=1
      elif (( fixable == 0 && button2_state == 1 )); then
        dialog_cmd "button2: disable"
        button2_state=0
      fi
    fi

    waited=0
    while (( waited < RECHECK_SECONDS )); do
      dialog_alive || return 0
      if (( DEADLINE > 0 && EPOCHSECONDS >= DEADLINE )); then
        log_msg "Open for ${MAX_OPEN_MINUTES} minutes, closing the window"
        dialog_cmd "message: Closing now. You can open this again from Self Service anytime."
        sleep 5
        dialog_cmd "quit:"
        return 0
      fi
      sleep 1
      (( waited++ ))
    done
  done
}

run_repair() {
  local i steps step=0 output finish_text rc
  local -a fix_rows trigger_rows store_rows names

  if [[ ! -x "$JAMF_BIN" ]]; then
    NOTICE="**Reinstall is not available on this Mac.** Please reach out to IT."
    return 0
  fi

  # Display order is install order, so Dev Tools go in their numbered order
  # and Xcode Command Line Tools and Homebrew land before what needs them.
  for i in "${DISPLAY_ORDER[@]}"; do
    [[ "${STATE_STATUS[$i]}" == "fail" && -n "${CAT_FIX[$i]}" ]] || continue
    fix_rows+=("$i")
    names+=("${CAT_NAME[$i]}")
    if [[ "${CAT_FIX[$i]}" == "appinstaller" ]]; then
      store_rows+=("$i")
    else
      trigger_rows+=("$i")
    fi
  done

  if (( ${#fix_rows} == 0 )); then
    NOTICE="Nothing is missing right now, so there is nothing to reinstall."
    return 0
  fi

  log_msg "Reinstall requested for: ${(j:, :)names}"
  steps=$(( ${#trigger_rows} + 1 ))
  build_repair_json "$steps"
  launch_dialog
  sleep 1

  for i in "${fix_rows[@]}"; do
    STATE_STATUS[$i]="pending"
    STATE_TEXT[$i]="Queued"
  done
  write_web_data

  if [[ -n "$RECON_PID" ]] && kill -0 "$RECON_PID" 2>/dev/null; then
    dialog_cmd "progresstext: Finishing the last inventory update…"
    wait "$RECON_PID"
  fi
  RECON_PID=""

  # Inventory first, so smart groups built on extension attributes see what is
  # missing before the triggers run, and so App Installers sees it too.
  if (( RECON_BEFORE_REPAIR )); then
    dialog_cmd "progresstext: Updating inventory so Jamf can see what is missing…"
    log_msg "Submitting inventory before reinstalling"
    "$JAMF_BIN" recon >> "$LOG_FILE" 2>&1
  fi
  (( step++ ))
  dialog_cmd "progress: ${step}"

  # App Installers titles have no trigger. Jamf redeploys them on its own
  # schedule once inventory shows them missing.
  for i in "${store_rows[@]}"; do
    REQUESTED[$i]=1
    STATE_STATUS[$i]="pending"
    STATE_TEXT[$i]="Requested from Jamf"
    log_msg "${CAT_NAME[$i]}: waiting on Jamf App Installers"
  done
  write_web_data

  # Everything else runs its install policy now, in display order.
  for i in "${trigger_rows[@]}"; do
    STATE_STATUS[$i]="wait"
    STATE_TEXT[$i]="Installing…"
    write_web_data
    dialog_cmd "progresstext: Installing ${CAT_NAME[$i]}…"
    log_msg "Running jamf policy -event ${CAT_FIX[$i]} for ${CAT_NAME[$i]}"
    output=$("$JAMF_BIN" policy -event "${CAT_FIX[$i]}" 2>&1)
    print -r -- "$output" >> "$LOG_FILE"
    recheck_row "$i"
    if [[ "$R_STATUS" == "fail" ]]; then
      # jamf prints this for a trigger no policy uses, a Mac out of scope, or
      # a policy whose execution frequency was already met.
      if [[ "$output" == *"No policies were found"* ]]; then
        R_STATUS="error"
        R_TEXT="No Jamf policy ran"
        log_msg "No policy ran for trigger ${CAT_FIX[$i]}. Check the trigger name, the policy scope, and that its frequency is Ongoing."
      else
        R_TEXT="Still missing"
      fi
    fi
    apply_result "$i" 1
    write_web_data
    log_msg "${CAT_NAME[$i]}: ${R_TEXT}"
    (( step++ ))
    dialog_cmd "progress: ${step}"
  done

  write_state
  write_requested

  # One more inventory, in the background, so Jamf reflects what just changed.
  # The script waits for it before it exits.
  "$JAMF_BIN" recon >> "$LOG_FILE" 2>&1 &
  RECON_PID=$!

  finish_text="Finished."
  (( ${#store_rows} )) && finish_text+=" Apps marked Requested arrive from Jamf App Installers on its own schedule, which can take a while."
  dialog_cmd "progresstext: ${finish_text}"
  dialog_cmd "button1text: Back to List"
  dialog_cmd "button1: enable"

  wait "$DIALOG_PID"
  rc=$?
  DIALOG_PID=""
  NOTICE="Reinstall finished. Anything still missing is marked in the list."
  (( rc == 0 )) || EXIT_AFTER_REPAIR=1
}

summary_line() {
  local i=$1 st="${STATE_STATUS[$i]}" tx="${STATE_TEXT[$i]}" p="${STATE_PATH[$i]}"
  case "$st" in
    fail)
      if [[ "$tx" == "Not installed" ]]; then
        tx="NOT INSTALLED"
      else
        tx="MISSING (${tx})"
      fi
      ;;
    pending) tx="NOT INSTALLED (requested from Jamf)" ;;
    wait)    tx="not checked yet" ;;
  esac
  if [[ -n "$p" && "$st" == (success|error) ]]; then
    [[ "$p" == "${USER_HOME}/"* ]] && p="~${p#"$USER_HOME"}"
    if [[ "${CAT_KIND[$i]}" == "app" ]]; then
      [[ "$p" == "~"* ]] && tx+=" (in ${p:h})"
    else
      tx+=" at ${p}"
    fi
  fi
  print -r -- "${CAT_NAME[$i]}: ${tx}"
}

# Reads the Mac's details for the summary once, since they don't change while
# the window is open and the summary is rebuilt after every check.
collect_mac_info() {
  if (( DEMO )); then
    USER_FULLNAME="Jamie Rivera"
    SUMMARY_LOGIN="jrivera"
    MAC_HOST="${ORG_NAME}-MBP-0142"
    MAC_SERIAL="DEMO00000000"
    MAC_MODEL="MacBook Pro"
    MAC_CHIP="Apple M5 Pro"
    MAC_OS="27.3.1"
    return 0
  fi
  MAC_HOST=$(/usr/sbin/scutil --get ComputerName 2>/dev/null)
  MAC_SERIAL=$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | /usr/bin/awk -F'"' '/IOPlatformSerialNumber/ { print $4 }')
  MAC_MODEL=$(/usr/sbin/sysctl -n hw.model 2>/dev/null)
  MAC_CHIP=$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null)
  MAC_OS="$(/usr/bin/sw_vers -productVersion 2>/dev/null) ($(/usr/bin/sw_vers -buildVersion 2>/dev/null))"
}

build_summary() {
  local i e checked
  local -a missing_names
  e=$LAST_CHECK_EPOCH
  (( e > 0 )) || e=$EPOCHSECONDS
  strftime -s checked '%A, %B %d, %Y at %I:%M %p %Z' "$e"

  print -r -- "Apps and tools on ${MAC_HOST:-this Mac}"
  print -r -- "Checked ${checked}"
  print
  print -r -- "User: ${USER_FULLNAME:-$SUMMARY_LOGIN} (${SUMMARY_LOGIN})"
  print -r -- "Serial: ${MAC_SERIAL}"
  print -r -- "Model: ${MAC_MODEL}${MAC_CHIP:+ (${MAC_CHIP})}"
  print -r -- "macOS: ${MAC_OS}"
  print -r -- "Login shell: ${USER_SHELL}"
  print
  print -r -- "APPLICATIONS"
  for i in "${DISPLAY_ORDER[@]}"; do
    [[ "${CAT_SECTION[$i]}" == "apps" ]] && summary_line "$i"
  done
  print
  print -r -- "DEV TOOLS, AS THE TERMINAL RUNS THEM"
  for i in "${DISPLAY_ORDER[@]}"; do
    [[ "${CAT_SECTION[$i]}" == "dev" ]] && summary_line "$i"
  done
  for i in "${DISPLAY_ORDER[@]}"; do
    [[ "${STATE_STATUS[$i]}" == (fail|pending) ]] && missing_names+=("${CAT_NAME[$i]}")
  done
  print
  if (( ${#missing_names} )); then
    print -r -- "Missing: ${(j:, :)missing_names}"
  else
    print -r -- "Missing: nothing"
  fi
  if [[ "$ENV_SOURCE" == "fallback" ]]; then
    print -r -- "Note: the login shell for ${CONSOLE_USER} could not be read, so tool paths reflect a default PATH."
  fi
  print -r -- "Report from ${SCRIPT_NAME} ${SCRIPT_VERSION}"
}

###############################################################################
# Setup and teardown
###############################################################################
setup_workdir() {
  WORK_DIR=$(/usr/bin/mktemp -d /private/var/tmp/${SCRIPT_NAME}.XXXXXX) || {
    print -u2 "Could not create a work folder"
    exit 1
  }
  # Dialog runs as the logged in user (see launch_dialog), so that user needs
  # to reach its two files. 711 lets them open a file by name without listing
  # the folder. Everything else in here stays root only.
  /bin/chmod 711 "$WORK_DIR"
  CMD_FILE="${WORK_DIR}/dialog.log"
  JSON_FILE="${WORK_DIR}/dialog.json"
  STATE_FILE="${WORK_DIR}/state"
  REQUESTED_FILE="${WORK_DIR}/requested"
}

# One window per Mac. A second launch brings the open window forward instead.
acquire_lock() {
  local other other_cmd
  if ! /bin/mkdir "$LOCK_DIR" 2>/dev/null; then
    other=$(/bin/cat "${LOCK_DIR}/pid" 2>/dev/null)
    if [[ -n "$other" ]] && kill -0 "$other" 2>/dev/null; then
      other_cmd=$(/bin/cat "${LOCK_DIR}/cmdfile" 2>/dev/null)
      [[ -n "$other_cmd" && -f "$other_cmd" ]] && print -r -- "activate:" >> "$other_cmd"
      log_msg "Already open on this Mac, brought the existing window forward"
      exit 0
    fi
    /bin/rm -rf "$LOCK_DIR"
    /bin/mkdir "$LOCK_DIR" || {
      log_msg "Could not create ${LOCK_DIR}"
      exit 1
    }
  fi
  print -r -- "$MAIN_PID" > "${LOCK_DIR}/pid"
  print -r -- "$CMD_FILE" > "${LOCK_DIR}/cmdfile"
  LOCK_HELD=1
}

cleanup() {
  # Background jobs can inherit this trap. Only the main script cleans up.
  [[ "$sysparams[pid]" == "$MAIN_PID" ]] || return 0
  [[ -n "$POLLER_PID" ]] && kill -KILL "$POLLER_PID" 2>/dev/null
  if [[ -n "$DIALOG_PID" ]] && kill -0 "$DIALOG_PID" 2>/dev/null; then
    print -r -- "quit:" >> "$CMD_FILE" 2>/dev/null
    sleep 0.5
    kill "$DIALOG_PID" 2>/dev/null
  fi
  (( LOCK_HELD )) && /bin/rm -rf "$LOCK_DIR"
  # The launchd job's script copy and plist. The job itself stays loaded but
  # idle until the next launch boots it out, and isn't reloaded after a
  # restart, since its plist never goes in /Library/LaunchDaemons.
  (( RUN_AS_JOB )) && /bin/rm -rf "$JOB_DIR"
  if (( KEEP_WORKDIR )); then
    log_msg "Debug: kept the work folder at ${WORK_DIR}"
  else
    [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && /bin/rm -rf "$WORK_DIR"
  fi
}

###############################################################################
# Sidebar logo
#
# Shown at the top of the sidebar when WINDOW_ICON is blank. Paste your own SVG
# between the two SVG lines, or leave it empty for no logo. It shows at 56
# points square on both light and dark backgrounds.
###############################################################################
IFS= read -r -d '' LOGO_SVG <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96">
  <rect width="96" height="96" rx="22" fill="#0b7285"/>
  <path d="M20 70 L45 27 L70 70" fill="none" stroke="#fff" stroke-width="12" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="72" cy="30" r="7" fill="#a5e5ef"/>
</svg>
SVG

###############################################################################
# Embedded row icons
#
# For catalog rows whose icon is embedded:<name>, when you can't host the image
# anywhere. Each value is base64 of a square PNG, 128 pixels is plenty:
#
#   EMBEDDED_ICONS[mytool]="$(base64 -i mytool.png)"
#
# Run that base64 command yourself and paste in what it prints.
###############################################################################

###############################################################################
# Entry points
###############################################################################

# Used when an MDM runs the script. Copies it aside and starts it as a one off
# launchd job, so the MDM's run finishes right away instead of lasting as long
# as the window stays open. launchd, not the MDM, owns the window from here.
launch_detached() {
  local other other_cmd plist a jlabel jlog
  local -a args
  if (( EUID != 0 )); then
    print -u2 "Handing the window to launchd needs root. Run this with sudo."
    exit 1
  fi

  # Already open: bring that window forward instead of opening a second one.
  other=$(/bin/cat "${LOCK_DIR}/pid" 2>/dev/null)
  if [[ -n "$other" ]] && kill -0 "$other" 2>/dev/null; then
    other_cmd=$(/bin/cat "${LOCK_DIR}/cmdfile" 2>/dev/null)
    [[ -n "$other_cmd" && -f "$other_cmd" ]] && print -r -- "activate:" >> "$other_cmd"
    log_msg "Already open on this Mac, brought the existing window forward"
    exit 0
  fi

  # The job from the last window is idle by now. Clear it so the label is free.
  /bin/launchctl bootout "system/${JOB_LABEL}" 2>/dev/null

  /bin/rm -rf "$JOB_DIR"
  if ! /bin/mkdir -p "$JOB_DIR" || ! /bin/cp "$SCRIPT_PATH" "${JOB_DIR}/${SCRIPT_NAME}.sh"; then
    log_msg "Could not copy the script to ${JOB_DIR}, opening the window inside this run instead"
    /bin/rm -rf "$JOB_DIR"
    run_window
  fi
  /bin/chmod 700 "$JOB_DIR" "${JOB_DIR}/${SCRIPT_NAME}.sh"

  # Same parameter positions as Jamf: 1 is the mode, 4 through 9 pass through.
  for a in /bin/zsh --no-rcs "${JOB_DIR}/${SCRIPT_NAME}.sh" --job "" "" "$4" "$5" "$6" "$7" "$8" "$9"; do
    json_str "$a"
    args+=("$REPLY")
  done
  json_str "$JOB_LABEL"; jlabel="$REPLY"
  json_str "$LOG_FILE";  jlog="$REPLY"
  plist="${JOB_DIR}/${JOB_LABEL}.plist"
  print -r -- "{\"Label\": ${jlabel}, \"ProgramArguments\": [${(j:, :)args}], \"RunAtLoad\": true, \"KeepAlive\": false, \"StandardErrorPath\": ${jlog}}" > "$plist"
  if ! /usr/bin/plutil -convert xml1 "$plist" >/dev/null 2>&1 || ! /usr/bin/plutil -lint "$plist" >/dev/null 2>&1; then
    log_msg "Could not write the launchd job plist at ${plist}"
    exit 1
  fi
  /usr/sbin/chown root:wheel "$plist"
  /bin/chmod 644 "$plist"

  if ! /bin/launchctl bootstrap system "$plist" 2>>"$LOG_FILE"; then
    # Better a window that holds the MDM's run open than no window at all.
    log_msg "launchctl could not start the window job ${JOB_LABEL}, opening the window inside this run instead"
    /bin/rm -rf "$JOB_DIR"
    run_window
  fi
  log_msg "Handed the window to launchd job ${JOB_LABEL}. This run is done."
  exit 0
}

# --status: the same checks with no window. Prints the IT summary.
status_mode() {
  require_user 1
  QUIET=1
  setup_workdir
  load_catalog
  build_layout
  init_state
  collect_mac_info
  check_all_sync
  build_summary
  exit 0
}

# The window needs swiftDialog 3 or later. On a Mac with Jamf, a missing copy
# gets one install attempt through DIALOG_TRIGGER first.
require_dialog() {
  local v get="Get version 3 or later from https://github.com/swiftDialog/swiftDialog/releases"
  if [[ ! -x "$DIALOG_BIN" && -n "$DIALOG_TRIGGER" && -x "$JAMF_BIN" ]] && (( EUID == 0 )); then
    log_msg "swiftDialog was not found, running jamf policy -event ${DIALOG_TRIGGER}"
    "$JAMF_BIN" policy -event "$DIALOG_TRIGGER" >> "$LOG_FILE" 2>&1
  fi
  if [[ ! -x "$DIALOG_BIN" ]]; then
    log_msg "swiftDialog was not found at ${DIALOG_BIN}. ${get}"
    exit 1
  fi
  autoload -Uz is-at-least
  v=$("$DIALOG_BIN" --version 2>/dev/null | /usr/bin/tr -d '[:space:]')
  if [[ -n "$v" ]] && ! is-at-least 3.0 "$v"; then
    log_msg "swiftDialog ${v} is too old for this window. ${get}"
    exit 1
  fi
}

run_window() {
  local fresh=0 rc
  require_dialog
  require_user
  setup_workdir
  acquire_lock
  load_catalog
  build_layout
  if (( ${#CAT_NAME[@]} == 0 )); then
    log_msg "The catalog is empty"
    exit 1
  fi
  init_state
  (( REINSTALL_ENABLED )) && [[ ! -x "$JAMF_BIN" ]] \
    && log_msg "The jamf binary was not found, so Reinstall Missing will not work"
  log_msg "${SCRIPT_NAME} ${SCRIPT_VERSION} starting for ${CONSOLE_USER} with ${#CAT_NAME[@]} rows"
  collect_mac_info

  precheck_start
  web_setup
  precheck_finish && fresh=1
  (( MAX_OPEN_MINUTES > 0 )) && DEADLINE=$(( EPOCHSECONDS + MAX_OPEN_MINUTES * 60 ))

  while true; do
    build_main_json "$NOTICE"
    NOTICE=""
    launch_dialog
    poller "$fresh" &
    POLLER_PID=$!
    fresh=1

    wait "$DIALOG_PID"
    rc=$?
    DIALOG_PID=""
    # KILL rather than TERM, so a version command in flight can't delay the
    # next window. State files are written atomically, so nothing is torn.
    kill -KILL "$POLLER_PID" 2>/dev/null
    wait "$POLLER_PID" 2>/dev/null
    POLLER_PID=""
    read_state
    read_requested

    case $rc in
      0)
        log_msg "Closed with Done"
        break
        ;;
      2)
        if (( REINSTALL_ENABLED )); then
          run_repair
          (( EXIT_AFTER_REPAIR )) && break
        else
          break
        fi
        ;;
      5)
        break
        ;;
      10)
        log_msg "Closed with Command Q"
        break
        ;;
      *)
        log_msg "swiftDialog exited with code ${rc}. Its own error output is in ${LOG_FILE}, just above this line."
        EXIT_CODE=1
        break
        ;;
    esac

    # The time limit restarts whenever a swiftDialog button reopens the window.
    # Clicks inside the page, like the filters and Copy Summary, never reach
    # the script, so with Reinstall Missing off it counts from opening.
    (( MAX_OPEN_MINUTES > 0 )) && DEADLINE=$(( EPOCHSECONDS + MAX_OPEN_MINUTES * 60 ))
  done

  if [[ -n "$RECON_PID" ]] && kill -0 "$RECON_PID" 2>/dev/null; then
    log_msg "Waiting for the inventory update to finish"
    wait "$RECON_PID"
  fi
  log_msg "Finished"
  exit "$EXIT_CODE"
}

usage() {
  print -r -- "${SCRIPT_NAME} ${SCRIPT_VERSION}

  --demo      Open the window with sample data. Nothing on the Mac is checked.
  --status    Run the checks and print the summary, with no window.
  --debug     Open the window and keep its working files afterward.
  --detach    Hand the window to launchd and finish. Needs sudo. Happens on its
              own when an MDM runs the script.
  --attach    Keep the window attached to this run, even under an MDM.
  --help      Show this.

With no option, it opens the window with this Mac's real results."
}

trap cleanup EXIT
trap 'exit 143' TERM INT HUP

case "$1" in
  --demo)
    DEMO=1
    RECHECK_SECONDS=10
    run_window
    ;;
  --status)
    status_mode
    ;;
  --debug)
    KEEP_WORKDIR=1
    run_window
    ;;
  --attach)
    run_window
    ;;
  --job)
    # Started by the launchd job that launch_detached set up.
    RUN_AS_JOB=1
    run_window
    ;;
  --detach|/)
    # Jamf passes the target volume, "/", as the first argument.
    launch_detached "$@"
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  -*)
    print -u2 "Unknown option: $1"
    usage >&2
    exit 2
    ;;
  *)
    # MDMs run scripts as root with no Terminal attached. From Terminal, stay
    # attached, with the log on screen.
    if (( EUID == 0 )) && [[ ! -t 0 && ! -t 1 ]]; then
      launch_detached "$@"
    fi
    run_window
    ;;
esac
