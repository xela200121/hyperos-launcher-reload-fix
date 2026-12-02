# HyperOS Launcher Fix

On the tested POCO running HyperOS 3, using **Clear all** in Recents could force-stop Nova Launcher through HyperOS's `OneKeyClean` routine. Returning Home could freeze briefly while Nova reloaded. This script adds Nova to the system's locked-apps list for the main Android user and preserves existing entries.

The fix was verified on one POCO device with HyperOS 3 and Nova Launcher. Results may vary by model and HyperOS version. **Root is not required.**

## Set up ADB

1. Use PowerShell 7.2 or newer. Download and extract [Android SDK Platform Tools](https://developer.android.com/tools/releases/platform-tools), then add the extracted `platform-tools` folder to your PATH. Open a new PowerShell window and run `adb version` to check.
2. On the phone, open **Settings → About phone** and repeatedly tap **OS version** until developer options are enabled. Open **Settings → Additional settings → Developer options** and turn on **USB debugging**. Menu names can vary by build.
3. Connect the phone with a USB data cable, unlock it, and accept the USB debugging prompt. Run `adb devices` and check that exactly one entry appears with the status `device`.

## Apply the fix

On GitHub, choose **Code → Download ZIP**, extract the archive, and open PowerShell 7 in the extracted folder. Run:

```powershell
.\fix.ps1
```

By default this locks Nova Launcher for the main user. To lock another installed app, replace the example package with its package name:

```powershell
.\fix.ps1 -Package com.example.app
```

**Reboot the phone after applying the fix.** On the tested device, the change took effect only after a reboot. Enter `y` when prompted or restart the phone manually.

## Check that it worked

After rebooting, open Nova and run the command below. Note the process ID (PID). Open Recents, tap **Clear all**, then run the same command again. If the PID stays the same, Nova's process survived. A different PID or no output means it did not survive that check.

```powershell
adb shell pidof com.teslacoilsw.launcher
```

## Restore the original setting

Keep the local backup next to `fix.ps1`. The first change saves the original setting for that device. Restoring replaces the whole list with that snapshot, including any lock-list changes made since the backup. Connect the same phone, run the command below, and reboot.

```powershell
.\fix.ps1 -Restore
```
