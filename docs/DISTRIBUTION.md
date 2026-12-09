# Distributions and install identities

This project ships two release identities from the same source tree. Both are first-party builds
of this code:

| Distribution | Release applicationId | Debug applicationId | Notes |
|---|---|---|---|
| `legacy` (default) | `com.android.deskclock` | `com.android.deskclock.dev` | Existing AOSP / LineageOS identity and update path. |
| `standalone` | `io.github.gxbangsong.gkuiclock` | `io.github.gxbangsong.gkuiclock.dev` | Independent package name that can coexist side by side with the built-in system clock. |

The source namespace (`com.android.deskclock`), class names, and upstream copyright/license
notices stay the same in both distributions. Only the install identity (`applicationId` and
manifest placeholders derived from `${applicationId}`) changes.

## Building

The distribution is selected with the `distribution` Gradle property. Anything other than `legacy`
or `standalone` fails the configuration.

```sh
./gradlew assembleDebug                               # build/outputs/apk/debug/DeskClock-debug.apk
./gradlew assembleRelease                             # build/outputs/apk/release/DeskClock-release.apk
./gradlew -Pdistribution=standalone assembleDebug     # build/outputs/apk/debug/DeskClock-standalone-debug.apk
./gradlew -Pdistribution=standalone assembleRelease   # build/outputs/apk/release/DeskClock-standalone-release.apk
```

The `legacy` file names stay unchanged so CI and `alarm-test.yml` keep working without changes.
A `standalone` build renames its packaged APK so it does not collide with `legacy`.

## Signing

Release signing is read only from environment variables (`KEYSTORE_FILE`, `KEYSTORE_PASS`,
`KEY_ALIAS`, `KEY_PASS`), never from repository files or `~/.gradle/gradle.properties`. See
`docs/WORKFLOW.md` for the automated CI release flow. Both distributions use the same release key:

- Because their `applicationId`s differ, Android treats `legacy` and `standalone` as two separate
  apps that can be installed side by side without uninstalling the system clock.
- Installing one does not upgrade or overwrite the other, and their alarms, timers, quick timers,
  shift schedules, holiday data, and preferences are stored in separate app sandboxes.

## Runtime identity isolation

| Place | Behavior across distributions |
|---|---|
| `AndroidManifest.xml` (`ClockProvider`) | `android:authorities="${applicationId}"` and `ClockContract.AUTHORITY = BuildConfig.APPLICATION_ID`, so `legacy` and `standalone` never collide on provider authority. |
| `AndroidManifest.xml` (`DigitalAppWidgetProvider`) | Uses `${applicationId}.ON_DAY_CHANGE` and `${applicationId}.WORLD_CITIES_CHANGED`, matching `BuildConfig.APPLICATION_ID` in Java. |
| `DeskClockBackupAgent` & `res/xml/data_extraction_rules.xml` | Backup agent uses `getPackageName() + "_preferences.xml"` dynamically; `data_extraction_rules.xml` includes both `com.android.deskclock_preferences.xml` and `io.github.gxbangsong.gkuiclock_preferences.xml`. |
| `ShortcutController` | Dynamic shortcuts use explicit `ComponentName` / `.setClass(mContext, ...)` targets, so shortcuts always launch the installed distribution. |
| Explicit Intents & PendingIntents | Alarm, timer, stopwatch, workday, and widget actions resolve within `context` / explicit component classes. |
| `Android.bp` (AOSP) | Unchanged (`legacy` Soong build). The `standalone` identity is a Gradle-only build. |
