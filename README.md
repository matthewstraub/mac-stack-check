# Mac Stack Check

A window that shows people every app and developer tool IT set up on their Mac, with the version they have right now.

![The Mac Stack Check window, listing apps and tools with their versions and a green check beside each one. Figma and one other item are marked as missing in red.](assets/screenshot.png)

Offer it in self service, and someone who thinks their Mac is missing something can check for themselves. If it is, they click **Copy Summary for IT** and send you exactly what's there and what isn't.

It's one zsh script that draws its window with [swiftDialog](https://github.com/swiftDialog/swiftDialog). It works with Jamf Pro, Fleet, or any MDM that can run a script.

## Try it

You need [swiftDialog 3](https://github.com/swiftDialog/swiftDialog/releases) on the Mac. You don't need an MDM or admin rights.

```bash
git clone https://github.com/matthewstraub/mac-stack-check.git
cd mac-stack-check
./mac-stack-check.sh --demo
```

That opens the window with sample data. Leave it open for about 20 seconds and you'll see pnpm go from missing to installed by itself, which is what happens for real when something finishes installing.

To check your own Mac against the sample list, run it with no option. To get the results as text instead of a window, use `--status`.

## What it's good at

- **It tells the truth about dev tools.** It asks the person's own login shell where each tool is, so if their nvm, Homebrew, or corepack version is the one that runs in Terminal, that's the version you see. Checking as root would report a different one.
- **It stays current while it's open.** Every row is rechecked every 30 seconds and changes in place.
- **It doesn't hold up your MDM.** When an MDM runs it, the script hands its window to launchd and finishes within a second, so other policies and scripts keep moving while the window stays open.
- **It looks like it belongs.** Apps use their own icons, and the window follows light and dark mode.

## Make it yours

Open `mac-stack-check.sh` and edit the first two sections.

**Make it yours** has your company name, sidebar logo, and accent colors. The sample company is Acme.

**Catalog** is the list of what to check, one line per row:

```
"app|Slack|/Applications/Slack.app"
"cli|GitHub CLI|gh|||tile:gh:#343a40"
"clt|Xcode Command Line Tools||||tile:</>:#1864ab"
```

| Kind | What it checks |
|---|---|
| `app` | An app at a path. You can list more than one path, and require a bundle ID. |
| `cli` | A command, found the way the person's terminal finds it |
| `node` | Node.js and nvm together, for teams where everyone uses nvm |
| `nvm` | nvm by itself |
| `clt` | Xcode Command Line Tools, or full Xcode |
| `rosetta` | Rosetta |

The comments above the catalog explain every field, including icons.

## Put it in self service

- **[Jamf Pro](docs/jamf-pro.md)**
- **[Fleet](docs/fleet.md)**
- **Any other MDM:** get swiftDialog onto your Macs, then add the script to self service so it runs as root with no options.

## Good to know

- **Requirements:** macOS 15 or later, because swiftDialog 3 needs it. Tested on macOS 15, 26, and 27 with swiftDialog 3.1.
- **What it reads:** app versions, and the version output of the tools in your catalog. It runs the person's shell startup files to get their PATH, the same as opening a Terminal window does.
- **What it sends:** nothing. It only uses the network if you give it an icon or logo by URL. The summary goes to the clipboard and nowhere else, and it includes the person's name, username, and serial number.
- **Logs:** `/private/var/log/mac-stack-check.log` when an MDM or sudo runs it, and `~/Library/Logs/mac-stack-check.log` when a person does.
- **It reports, it doesn't enforce.** It shows what's installed, not whether it's the version you want.
- **Reinstall Missing** is a button that runs your Jamf policies for anything that's missing. It's built, but it's off by default and hasn't had much real use, so test it well before you turn it on. The details are in the Jamf guide.

## Run the tests

```bash
./test/run-tests.zsh
```

They cover how the script behaves under Jamf Pro, Fleet, sudo, and a regular user, with stand ins for root, launchd, and swiftDialog.

Every change also gets [tested for real](test/on-a-real-mac.zsh) on GitHub's macOS 15 and 26 machines. The script runs as root in the background the way an MDM runs it, the real window opens, and apps and tools get installed and removed while it watches.

The YAML in the Fleet guide is [applied to a real Fleet server](test/fleet-guide.sh) whenever it changes. There's also a [complete run on Fleet](test/fleet-agent.zsh), where a Mac enrolls with Fleet's own agent, gets swiftDialog from the guide's policy, and opens the window from self-service.

## License

[MIT](LICENSE). Built by [Matt Straub](https://mattstraub.com). Not affiliated with Jamf, Fleet, or the swiftDialog project.
