# Mac Stack Check with Jamf Pro

Three pieces: swiftDialog on your Macs, the script, and a Self Service policy that runs it. Start with one test Mac and widen the scope once it looks right.

## 1. Get swiftDialog onto your Macs

Skip this if you already deploy swiftDialog 3.

1. Go to **Settings > Computer management > Scripts** and add [`extras/install-swiftdialog.sh`](../extras/install-swiftdialog.sh). It downloads a specific version, checks who signed it, and does nothing on Macs that are already current.
2. Create a policy that runs it:

| Setting | Value |
|---|---|
| Display name | Install swiftDialog |
| Triggers | Enrollment Complete, and Custom: `install-swiftdialog` |
| Execution frequency | Ongoing |
| Scope | Every Mac that will get Mac Stack Check |

The custom trigger matters. If swiftDialog is ever missing when someone opens the window, the script runs this policy by itself.

For Macs that are already enrolled, add Recurring Check-in until they all have it.

## 2. Add the script

Add `mac-stack-check.sh` under **Scripts**. Paste it from a plain text editor like VS Code, since rich text apps can swap in curly quotes that break it.

You can leave the parameters alone and edit the settings in the script, or label them like this and set them per policy:

| Parameter | Label |
|---|---|
| 4 | Window title |
| 5 | Seconds between checks |
| 6 | Close after this many minutes |
| 7 | Sidebar logo, file path or URL |
| 8 | Extra line under the message |
| 9 | swiftDialog install trigger |

A blank parameter uses the script's own setting.

## 3. Make the Self Service policy

| Setting | Value |
|---|---|
| Display name | Your window title, like Acme Apps & Tools |
| Triggers | None |
| Execution frequency | Ongoing |
| Scripts | Mac Stack Check |
| Self Service | On, with both button names set to **Open** |
| Icon | [`assets/icon.png`](../assets/icon.png) |
| User interaction | Leave the start and complete messages empty, or people get a notification every time they open it |

Setting both button names keeps Self Service from calling it "Reinstall" after the first time.

## 4. Check it

1. Open it from Self Service on your test Mac. The policy should finish almost right away, and the window should appear a few seconds later and stay open.
2. That Mac's policy log should end with `Handed the window to launchd job com.acme.mac-stack-check. This run is done.`
3. Open it on a developer's Mac or two, and compare the Dev Tools rows with what their Terminal says. If their shell setup is unusual, this is where you'd see it.

If something's off, look at the log on that Mac:

```bash
sudo tail -n 40 /private/var/log/mac-stack-check.log
```

To update later, paste the new version into the same script. Nothing else changes.

## Reinstall Missing

This adds a button that fixes what's missing by running your Jamf policies. **It's off by default and hasn't had much real use, so test it well first.**

To turn it on, set `REINSTALL_ENABLED=1` in the script, then fill in the `reinstall` field for each row in the catalog:

- **A policy's custom trigger**, like `homebrew`. The policy has to be in scope and set to **Ongoing**, because a once per computer policy won't run a second time.
- **`appinstaller`**, for Jamf App Installers and App Store titles. Those have no trigger, so the script sends inventory, and the row says "Requested from Jamf" until Jamf installs it again.

```
"app|Slack|/Applications/Slack.app|appinstaller"
"cli|Homebrew|brew|homebrew||tile:br:#b35c00"
```

If a row ends up saying "No Jamf policy ran", check the trigger's spelling, the policy's scope, and its frequency.
