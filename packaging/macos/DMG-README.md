# Deskflow

One app that shares your keyboard and mouse and switches the shared monitor between
the two Macs. Apple silicon, macOS 15 or newer. Nothing to compile.

1. On the personal Mac, double-click **Install Personal Mac.command**.
   On the work Mac, double-click **Install Work Mac.command**.
   If macOS blocks it, right-click the file and choose **Open**, or use
   **System Settings > Privacy & Security > Open Anyway**.
2. Turn **Deskflow** on in **System Settings > Privacy & Security > Accessibility**.
   It starts on its own once the switch is on.
3. Allow **Local Network** access if macOS asks.
4. If the installer says the monitor is not paired, choose **Pair Monitor** in the
   Deskflow menu and approve the prompt on the screen.

The installer replaces `/Applications/Deskflow.app`, moves any old
`Deskbridge.app` to the Trash, keeps your Deskflow settings and `~/.deskbridge`,
and starts Deskflow at login. It may ask for an administrator password.

Always install with the command file. Dragging the app across by hand skips the
cleanup of the old Deskbridge app.
