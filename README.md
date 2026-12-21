# Dock Minimize

Click the Dock icon of the app you're already using, and its windows minimize.
Click it again and they come back, as usual.

## Build and install

1. Install the compiler if you don't have it: `xcode-select --install`
2. In Terminal, in this folder: `chmod +x build.sh && ./build.sh`
3. Move `Dock Minimize.app` to `/Applications` and open it.
4. When macOS asks, turn it on under **System Settings › Privacy & Security › Accessibility**.
   It starts working a couple of seconds after you allow it, no relaunch needed.

A small Dock-shaped icon appears in the menu bar. Its **Settings…** window guides you through the Accessibility permission, then lets you pick what a click does, launch at login, and hide the menu bar icon (open the app again from Applications to get back to Settings).

## Notes

- Hold Cmd, Option, Control or Shift while clicking to get the normal Dock behavior.
- It only acts when the app has windows that can be minimized, so clicking Finder with no windows still opens one.
- Full-screen windows can't be minimized by macOS, so they're skipped.
- You can't drag the active app's icon out of the Dock while this is enabled (the click is used to minimize). Turn it off in the menu, or switch to another app first.
- If you rebuild the app, macOS treats it as a new app: remove the old entry in the Accessibility list and allow it again.

## MacMod's plug-in

Dock Minimize is also one of the tools in [MacMod's](https://github.com/Tcord360/MacMods).
Every push to `main` builds the plug-in (`macmod/build_module.sh`) and publishes it to the `macmod`
release; MacMod's update button installs it from there, without updating MacMod's itself.
The plug-in and the app share their settings.
