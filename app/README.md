# Noolflow app (Flutter)

Android app (Flutter) that signs in with mobile number + password against the Cloudflare backend in `../backend`.

- **Login:** mobile number + password. There's no sign-up in the app; an admin creates accounts (`../backend/scripts/admin.sh`).
- **Dashboard:** greeting, account and server status, profile, quick actions.
- **Settings:** profile, change password, active sessions (sign out one or all devices), app updates (check now, check automatically, download automatically), sign out.
- **In-app updates:** the app asks the backend for a newer build, downloads the APK from Cloudflare R2, checks its SHA-256, then installs it with Android's PackageInstaller. A release marked mandatory blocks the app until the user updates. On Android 12+ installs can skip the confirmation tap once the app has installed one update itself.
- **Notifications:** after sign-in the app asks for permission (or turn it on in Settings → Notifications). New messages pop up as system notifications, and the bell on Home opens the inbox. Tapping an update notification opens the updater. Send messages with `../backend/scripts/admin.sh notify`.
- **Bottom bar:** Dashboard, Ledger (orders), a round orange **New order** button in the middle, Contacts (mills, parties, drivers, vehicles, warehouses, petrol bunks), Pending. Settings opens from the profile picture on the dashboard.
- **Pending tab:** Vehicles (trips not delivered, with one-tap Pending / In transit / Delivered, plus free vehicles), Parties (payments they still owe you), Mills (yarn payments party → mill with Mark paid, and mill balances). Parties and mills have Call and WhatsApp buttons; WhatsApp sends a bill (bill no., yarn, transport, tax on yarn, payments, balance) for the unpaid part of their account (`lib/bill.dart`).
- **Names:** in the app a supplier is called a **Mill** and a customer a **Party** (English and Tamil). The API keeps `supplier`/`customer`.
- **Orders:** one trip from a mill to one or more parties ("Add another party (same trip)"); each party has its own bundles × kg, drop point (warehouse and/or drop area), bill no. and transport per bundle. Shared: vehicle and driver, loading per bundle, other expenses, tax (GST %, on the yarn only — two-way on our bill, one-way on the yarn the party pays the mill) and optional commission per bundle (paid by the mill). One way = transport profit; Two way = transport + yarn profit per kg.
- **Delivered** asks for each party's delivery challan no. (also in the order form). **Delete** only hides orders, payments, fuel and contacts — nothing is erased.
- **Driver salary** is set per day on the driver (Contacts → Drivers) and counted once a day, however many trips. **Fuel** (dashboard → Fuel, or a petrol bunk's account): each fill goes on credit to the petrol bunk and counts as an expense. Both show in the dashboard balance, not in single orders.
- **Party ledgers:** every party, mill and driver has a credit/debit statement with Debit / Credit buttons (payments and adjustments).
- **Yarn payment (Party → Mill):** every one-way order shows the yarn amount the party owes the mill, with a Pending / Paid status you set. It is for tracking only and never touches your accounts.
- **Required updates:** a release published with `--mandatory` shows a full-screen "Update required" page above every screen until it's installed.
- **Brand:** logo colours (navy `#011A44`, orange `#FE4302`) and the Plus Jakarta Sans font, bundled in the app. Icons, splash screen and favicon are generated from `assets/logo/`.

## Publish a new version

```bash
./tool/release_android.sh "What's new in this version"              # normal update
./tool/release_android.sh "Security fix" --mandatory                # users must update
```

The script bumps `version:` in `pubspec.yaml`, builds a signed APK, uploads it to R2 and registers it.
Installed apps pick it up the next time they're opened or brought back to the foreground, at most every 30 minutes.

## Push notifications (Firebase)

Notifications reach the phone instantly, even with the app closed, through Firebase Cloud Messaging.
Until Firebase is set up, the app falls back to checking the server: every minute while open, about every 15 minutes in the background.

One-time setup (about 5 minutes):
1. Go to https://console.firebase.google.com and **Add project**, for example "noolflow". Google Analytics is optional.
2. **Add app → Android**, package name `com.noolflow.app`, then **Register**. Download `google-services.json` and save it as `app/android/app/google-services.json`.
3. **Project settings → Service accounts → Generate new private key**. Save the file as `backend/.fcm-service-account.json`. It's secret and gitignored.
4. Run `./tool/enable_push.sh "Instant notifications"`. It uploads the key to Cloudflare and publishes a new version.

## ⚠️ Signing key: back it up

`android/noolflow-release.jks` + `android/key.properties` sign every release (both gitignored).
**If they're lost, existing installs can never be updated in-app again.** Store copies somewhere safe, such as a password manager.

## Reviewing the UI without a phone

Renders the real screens with fake data to PNG files:

```bash
NOOLFLOW_SHOTS=/some/folder flutter test test/screenshots_test.dart --update-goldens
```

Tamil text on buttons shows as boxes in these images only (the test renderer has no Android system fonts); phones draw it normally.

## Develop

```bash
flutter pub get
flutter run                     # on the connected phone
flutter test && flutter analyze
dart run flutter_launcher_icons && dart run flutter_native_splash:create   # after changing the logo
```
