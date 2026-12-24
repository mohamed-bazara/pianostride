# Backups and restoring

## Your data

The data is not stored in the app but in the app's data folder, which macOS protects:
`~/Library/Containers/de.tastenweg.app/Data/Library/Application Support/Tastenweg/`. A new version replaces only the
program; the data folder stays. (Pianostride was called “Tastenweg” until December 2026. The bundle ID and the folders
keep the old name so that nobody loses progress or permissions.)

This is how the data is protected:

1. **Updates never recreate the database.** It changes only through named, additive migrations. So far there is exactly
   one (`v1`); every version can open the data of every other version.
2. **Automatic backup before every update.** When a newly installed version starts for the first time, the app first
   copies the database (progress), `Calibration` (calibration, sound templates) and `Library` (imported sheet music) to
   `…/Tastenweg/Sicherungen vor Updates/<date time>/`. The ten newest backups stay; only folders the app created there
   itself are deleted. Recordings are left out to save space. Settings → Data → Backup → “Backups Before Updates” shows
   how many there are.
3. **Daily backup in “Documents”.** Shortly after launch and then every hour, the app checks whether the last backup is
   older than 20 hours. If so, it writes `~/Documents/.Tastenweg.nosync/Pianostride Backup <date>.zip`: all profiles
   (database, own sheet music, recordings, picture), the profile list, the calibration and the progress values from the
   settings. One file per day, the seven newest stay. Older files called `Tastenweg-Sicherung <date>.zip` are recognized
   and counted too. The folder is hidden (leading dot) and is not uploaded to iCloud because of `.nosync`; Time Machine
   backs it up with “Documents”. The first time, macOS asks whether the app may access “Documents” – allow it.
4. **Backup by hand:** Settings → Data → Backup → “Back Up …” writes the same ZIP file to a place of your choice, e.g. a
   USB stick.
5. **Safety copies.** Before “Reset Progress” and “Delete Profile” the app copies that profile to
   `…/Tastenweg/Sicherheitskopien/<date time>/` (reason and ID in the `LIESMICH.txt`). The 20 newest safety copies stay.
   They count separately from the backups before updates; neither pushes out the other.

Further profiles live in `…/Tastenweg/Profile/<ID>/` (own database, `Library`, `Recordings`); the list is in
`profiles.json`. All profiles share the calibration, because it belongs to the microphone and the keyboard.

**Not part of the backups before updates:** a few markers live in the app's settings instead of the database: overnight
checks passed, finished steps of guided pieces and training levels. Updates don't touch them. The ZIP backups contain
them (`preferences.json`).

## Restoring a ZIP backup

1. Open Pianostride, Settings → Data → Backup → “Choose Backup …”.
2. The dialog opens the folder of the daily backups. Choose the file you want. (Otherwise press ⇧⌘G in the dialog and
   enter `~/Documents/.Tastenweg.nosync`.)
3. The confirmation names the date of the chosen backup and of the newest daily one, so a wrong pick stands out. Confirm.
   The app first checks the whole file. Only when everything is readable does it save the current state of all profiles to
   `…/Tastenweg/Sicherheitskopien/<date time>/`, replace the data and relaunch. To go back, choose that ZIP file.
   Profiles that exist only on this Mac stay; if there would be more than five profiles, the app refuses without changing
   anything.
4. If a backup is already gone from the folder (only seven stay), Time Machine usually still has it.

A ZIP file from the time before profiles is restored only into the open profile.

## Restoring an automatic backup or safety copy by hand

Use this if a new version damaged data, or a profile was reset or deleted by mistake.

1. Quit Pianostride (⌘Q).
2. In the Finder, press ⇧⌘G and open
   `~/Library/Containers/de.tastenweg.app/Data/Library/Application Support/Tastenweg/`.
3. Move `tastenweg.sqlite`, `tastenweg.sqlite-wal` and `tastenweg.sqlite-shm` (if present) to a new folder on the
   desktop, so the current state is kept.
4. **Copy** the database files from the folder you want in `Sicherungen vor Updates` or `Sicherheitskopien` to this place
   (hold ⌥ while dragging, so the backup stays). If needed, do the same with `Calibration` and `Library`. For a further
   profile, do this in `Profile/<ID>/`. A deleted profile only appears again if it is listed in `profiles.json`; the
   easiest way is to create a new profile and fill its folder with the copy.
5. Install the matching app version and start it.

Always restore the backup that was made *before* the update, together with the version that was installed before it.

**If the app can't open your data,** it says so at launch. Quit it and continue here; the stored data and the backups
stay unchanged.

## Installing an earlier version

Quit the app first. The Git tags `version-7` to `version-11` mark earlier versions (in German, called “Tastenweg”):

```bash
git checkout version-11 && tools/build-app.sh Release --install && git checkout main
```

This changes only the app, not your data. Versions 7 and 8 know no profiles; they open the first profile and leave the
others alone.
