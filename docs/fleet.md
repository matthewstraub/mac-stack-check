# Mac Stack Check with Fleet

Two pieces: swiftDialog on your Macs, and the script as a self-service item. You'll need Fleet Premium for self-service and Fleet-maintained apps.

Everything here is tested on Fleet 5, from enrolling a Mac to clicking **Run**.

![Fleet's self-service page, with Acme Apps & Tools in the list and a Run button next to it](../assets/fleet-self-service.png)

## 1. Edit the script

Fleet doesn't pass settings to scripts the way Jamf does, so set your company name, colors, and catalog in `mac-stack-check.sh` before you upload it.

## 2. Get swiftDialog onto your Macs

swiftDialog is a [Fleet-maintained app](https://fleetdm.com/guides/fleet-maintained-apps), so there's nothing to package.

1. Go to **Software**, pick your fleet, and select **Add software**. Find swiftDialog and add it.
2. Go to **Policies** and add a policy with this query:

```sql
SELECT 1 FROM apps WHERE bundle_identifier = 'au.csiro.dialog' AND path != '/opt/orbit/bin/swiftDialog/macos/stable/Dialog.app';
```

3. Back on the **Policies** page, select the pencil icon in that policy's **Automation** column, choose **Install software**, and pick swiftDialog.

Keep the `path` part of that query. Fleet uses its own private copy of swiftDialog for Mac setup and migration, and without that line the policy can pass on a Mac where this script can't find swiftDialog.

## 3. Add the script to self-service

1. Go to **Software**, pick your fleet, and select **Add software > Custom package**.
2. Choose `mac-stack-check.sh`, check **Self-service**, and select **Add software**.
3. Find it in the **Library** tab and select the pencil icon to add [`assets/icon.png`](../assets/icon.png) and a category.

Fleet calls this a [script-only package](https://fleetdm.com/guides/deploy-software-packages#script-only-packages). It runs as root, which is what the checks need.

## Or do it all with GitOps

```yaml
policies:
  - name: macOS - swiftDialog installed
    platform: darwin
    query: "SELECT 1 FROM apps WHERE bundle_identifier = 'au.csiro.dialog' AND path != '/opt/orbit/bin/swiftDialog/macos/stable/Dialog.app';"
    install_software:
      fleet_maintained_app_slug: swiftdialog/darwin

software:
  fleet_maintained_apps:
    - slug: swiftdialog/darwin
  packages:
    - path: ../platforms/macos/scripts/mac-stack-check.sh
      display_name: Acme Apps & Tools
      self_service: true
      categories:
        - "🛟 Support"
      icon:
        path: ../platforms/all/icons/mac-stack-check.png
```

## 4. Check it

1. On a test Mac, click the Fleet icon in the menu bar, choose **Self-service**, and select **Run**. Give it up to half a minute, since Fleet's agent picks up requests on a timer. The window opens, and Fleet marks it finished while the window stays open.
2. Open it on a developer's Mac or two, and compare the Dev Tools rows with what their Terminal says. If their shell setup is unusual, this is where you'd see it.

If something's off, look at the log on that Mac:

```bash
sudo tail -n 40 /private/var/log/mac-stack-check.log
```

The Reinstall Missing option only works with Jamf Pro, so leave `REINSTALL_ENABLED` at 0.
