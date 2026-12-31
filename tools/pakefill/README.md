# PakeFill

Fill logins from a Bitwarden vault into Pake apps on macOS with a global hotkey.

A Pake app runs in the system WebView, which cannot load browser extensions, so the Bitwarden extension is not available there. PakeFill is a small menu-less helper that fills the login for you.

| Hotkey | Action                                                  |
| ------ | ------------------------------------------------------- |
| ⌃⌥L    | Fill username and password into the focused login form, and the one-time code when the form asks for one |
| ⌃⌥T    | Fill the one-time code (TOTP) stored on the vault entry |

When the vault entry stores a one-time code, ⌃⌥L also fills it:

- On a form that asks for the code right after the password, it moves to that field and fills it.
- On a second login page that asks only for the code, press ⌃⌥L in the code field.

A field counts as a code field when its placeholder, label or id mentions a one-time, verification or authenticator code (for example "6-digit code", "TOTP", "验证码"). Other fields get nothing extra; ⌃⌥T always fills the code into whatever field has focus.

Passkeys are not supported. A passkey's private key cannot be exported from the vault, and a Pake app only offers passkeys it created itself (see the FAQ).

## Requirements

- macOS 13 or later, Xcode command line tools (`swiftc`, `codesign`)
- [`rbw`](https://github.com/doy/rbw) installed, logged in and unlocked. PakeFill reads the vault only through `rbw`.

## Build and run

```sh
sh tools/pakefill/build.sh ~/pake-apps
open ~/pake-apps/PakeFill.app
```

On first use macOS asks for **Accessibility** permission (System Settings → Privacy & Security → Accessibility). PakeFill needs it to read the page address and to type into the app. The build is ad-hoc signed with a designated requirement on the bundle identifier from `Info.plist`, so the permission survives rebuilds. A build from before this change needs the old Accessibility entry removed and the app added again once. Trade-off: any ad-hoc signed app with the same identifier would match the grant.

To start it at login, add `PakeFill.app` to System Settings → General → Login Items.

## How it picks the account

1. It only acts when the frontmost app is a Pake app (its executable is named `pake-…`).
2. It reads the address of the page in the front window through the accessibility API.
3. If the address cannot be read, it falls back to the URL the app was packaged with. That comes from `apps.tsv` in `PAKEFILL_HOME` (default `~/pake-apps`), one app per line:

   ```text
   <App name><TAB><https://packaged.url/>
   ```

4. Vault entries are matched by host, then by registrable domain.
5. With several matches it shows a chooser and remembers the last choice per host. When the address could not be read, or nothing matched, it always asks before filling.

The chooser has a search field that has focus when it opens. Typing filters the list by entry name, username and website, and every word typed must match. Use ↑ and ↓ to move, Return to fill, and Esc to cancel. The last choice for the site is listed first.

## Safety behaviour

- A password is pasted only into a field that macOS reports as a secure text field. If the field cannot be identified, the password is put on the clipboard for 30 seconds instead and you paste it yourself.
- Pasting goes through the clipboard for a moment. The previous clipboard text is restored right after, and the entry is marked as concealed for clipboard managers that honour `org.nspasteboard.ConcealedType`.
- The log (`$PAKEFILL_HOME/logs/pakefill.log`) records the app, the host and which fields were filled. It never records usernames, passwords or codes.

## Diagnostics

Both commands are read-only and print no secrets.

```sh
PakeFill.app/Contents/MacOS/PakeFill --check   # permission, vault state, matches per app in apps.tsv
PakeFill.app/Contents/MacOS/PakeFill --probe   # page address read from each running Pake app
```

## Limits

- macOS only.
- The page address is readable only while the app has a visible window that exposes its web area. Otherwise the packaged URL is used and PakeFill asks for confirmation.
- Sites that split login over two pages need the hotkey once per page.
