# noolflow-api

Backend API on **Cloudflare Workers**, built with **Hono**.

Live: https://noolflow-api.tamizhanskgaming.workers.dev

| Concern | How it's handled |
|---|---|
| Framework | Hono (tiny, built for Workers) |
| Database | Cloudflare D1 (SQLite) – `noolflow-db` |
| Caching | Workers KV: user profile, latest-release lookup, signed-out session list |
| App releases | Cloudflare R2 bucket `noolflow-releases` (APK files) |
| Load balancing / scale | Workers run in every Cloudflare data center and scale automatically; Smart Placement keeps code near the DB |
| Rate limiting | 10/min per IP on login/admin routes, 300/min on `/api/*` |
| Passwords | PBKDF2-SHA256, 100k iterations, random salt, constant-time compare |
| Sessions | One row per signed-in device. 15-min access token + 30-day rotating refresh token (stored hashed). Signing a device out takes effect immediately |
| Brute force | Account locked 15 min after 5 failed logins; equal timing for unknown numbers |
| Headers | HSTS, CSP, X-Frame-Options, nosniff, CORS allow-list, 64 KB body limit |

## Users

Login is **mobile number + password**. There is **no public sign-up**: an admin creates accounts.
A bare 10-digit number is treated as Indian (`+91`); change `DEFAULT_COUNTRY_CODE` in `wrangler.jsonc` if needed.

```bash
./scripts/admin.sh create-user 9876543210 "Full Name" 'Passw0rdHere'
./scripts/admin.sh list-users
./scripts/admin.sh reset-password <user-id> 'NewPassw0rd'   # also signs them out everywhere
./scripts/admin.sh disable-user <user-id>                   # / enable-user / delete-user
```

The admin key is in `backend/.admin.env` (gitignored, never commit it). Rotate it with
`npx wrangler secret put ADMIN_KEY` and update the file.

## Admin console

**https://noolflow-api.tamizhanskgaming.workers.dev/admin/** (local: http://localhost:8787/admin/).

Sign in with the **6-digit code from Authy** (or any authenticator app); no password. A code opens the console for
12 hours in that browser tab. Each code works once, and every 5 wrong codes lock sign-in (15 min, then 30 min, …
up to 24 h) until a right code is entered.

- The authenticator secret is the `ADMIN_TOTP_SECRET` worker secret; a copy is in `backend/.admin.env` (gitignored).
  To add it to a new phone, make a QR of
  `otpauth://totp/Noolflow:Admin?secret=<ADMIN_TOTP_SECRET>&issuer=Noolflow` or type the secret into Authy by hand.
- New secret (old phones stop working): generate 20 random bytes as base32, then
  `npx wrangler secret put ADMIN_TOTP_SECRET`, update `.admin.env` and `.dev.vars`, and scan the new QR.
- Locked out by wrong codes: `npx wrangler d1 execute noolflow-db --remote --command "UPDATE admin_totp SET fail_count = 0, locked_until = 0"`.
- Scripts (`admin.sh`, tests) still use the `X-Admin-Key` header with `ADMIN_KEY`.

- **Overview**: users, devices, orders/payments per day (30 days, IST), app versions in use, busiest accounts.
- **Users**: search, add, edit name, reset password, sign out all devices, disable/enable, delete (types the last
  4 digits to confirm; a `before-delete` backup is taken first because delete erases all the user's data).
- **Database & backups**: size, rows per table, backups.

Files: `public/admin/` (static, strict CSP in `public/_headers`); API: `src/routes/admin.ts`, sign-in:
`src/routes/admin-auth.ts` (+ `src/lib/totp.ts`, tables `admin_sessions`, `admin_totp`).

### Backups

A backup is a full SQL dump (schema + every row) stored in the private R2 bucket `noolflow-backups`.

- **Daily** at 03:00 UTC (08:30 IST) from the cron; the newest 30 daily backups are kept.
- **Manual**: "Back up now" in the console (never removed automatically).
- **Before delete**: taken automatically before a user is deleted; the newest 20 are kept.

Restore (command line only, on purpose): download the `.sql` from the console, then

```bash
npx wrangler d1 create noolflow-restore
npx wrangler d1 execute noolflow-restore --remote --file=noolflow-<backup>.sql
```

check the data, point the `DB` binding in `wrangler.jsonc` at the new database and deploy.

## API

Protected routes need `Authorization: Bearer <accessToken>`.

| Method | Path | Body / query | Notes |
|---|---|---|---|
| POST | `/api/auth/login` | `{ phone, password, device?: {name, platform, appVersion} }` | Returns user + tokens + sessionId |
| POST | `/api/auth/refresh` | `{ refreshToken }` | New tokens; old refresh token stops working |
| POST | `/api/auth/logout` | – | Signs out this device |
| GET | `/api/auth/me` | – | Current user |
| POST | `/api/auth/change-password` | `{ currentPassword, newPassword }` | Signs out all other devices |
| GET | `/api/auth/sessions` | – | Signed-in devices (`current: true` = this one) |
| DELETE | `/api/auth/sessions/:id` | – | Sign out one device |
| POST | `/api/auth/sessions/revoke-others` | – | Sign out every other device |
| GET/POST/PATCH/DELETE | `/api/ledger/{customers,suppliers,drivers,vehicles,warehouses,bunks}` | – | The user's own records (drivers have `dailySalary`) |
| GET/POST/PUT/DELETE | `/api/ledger/fuel` | – | Fuel fills (date, vehicle, petrol bunk, litres, amount, bill no.); `?from&to&vehicleId&bunkId` |
| GET/POST/PUT/DELETE | `/api/ledger/orders` | `?from&to&q&limit` | Orders; totals (profit & loss) for the date range |
| GET | `/api/ledger/orders?status=…&yarn=pending\|paid` | – | Order list filters used by the Pending tab (`yarn` = one-way, not cancelled) |
| POST | `/api/ledger/orders/:id/yarn-payments` | `{dropId, full?, amount?, date, method?, note?}` | Yarn payment (party → mill, one-way orders): the full balance (`full: true`) or a part (`amount`). Each payment is logged; the drop is paid once the payments cover yarn + GST |
| DELETE | `/api/ledger/orders/:id/yarn-payments/:pid` | – | Remove (hide) a yarn payment; the balance is recalculated |
| PATCH | `/api/ledger/orders/:id/yarn-payment` | `{status: pending\|paid}` | Apps before 1.6: Paid = pay the rest today, Pending = hide the drop's payments |
| GET | `/api/ledger/statement/:kind/:id` | `?from&to` | Credit/debit statement of a customer, supplier or driver |
| POST/PUT/DELETE | `/api/ledger/payments` | – | Payments and manual debit/credit adjustments |
| GET | `/api/ledger/balances`, `/api/ledger/summary` | – | Outstanding amounts; dashboard figures |
| GET | `/api/notifications` | `?since=<epoch>` | Broadcasts, plus the user's own when a token is sent |
| GET | `/api/app/latest` | `?platform=android&build=N` | Is a newer build available? (public) |
| GET | `/api/app/download/:id` | – | Streams the APK from R2 (public) |
| * | `/api/admin/...` | `Authorization: Bearer` (console, after `/api/admin-auth/login`) or header `X-Admin-Key` (scripts) | Users, stats, backups, releases |

## Order money rules

- **Per bundle:** transport = bundles × transport rate, loading = bundles × loading rate, commission = bundles × commission rate. Rates are typed on each order and saved with it.
- **Delete only hides:** orders, payments, fuel entries and contacts get `deleted_at` (migration 0014); every list, total, balance and statement leaves them out, but nothing is removed. Adding a hidden contact again (same mobile number / vehicle number / name) brings back the same record with its history. Hiding a driver unassigns his vehicles.
- **Challan no.:** per drop (`order_drops.challan_no`); `PATCH /orders/:id/status` takes optional `challans: [{dropId, challanNo}]` when marking delivered. Drop ids from before v1.5 are 32-hex (not UUID format), so drop ids are validated as plain strings.
- **Drops:** one order = one trip from a mill, delivering to one or more parties (`order_drops`, max 10). Each drop has its own party, bundles × kg, drop point, bill no., transport per bundle and (one-way) yarn payment status. The order row holds the totals and mirrors drop 1.
- **Profit (per order)** = transport − loading − other expenses, + yarn kg × profit per kg (two-way only), ± commission. Orders saved before v1.5 keep their per-trip driver salary and diesel.
- **Driver salary is per day:** `drivers.daily_salary_paise`, paid once for each day the driver has at least one (non-cancelled) order, however many trips (`driver_days`; the rate is copied when the day is first used). Days whose older orders already carry a trip salary get no day salary.
- **Fuel:** filled at petrol bunks (`bunks`), entered in `fuel_entries`; credited to the bunk's account and counted as an expense.
- **Period totals** (`/api/ledger/orders` totals, dashboard P&L): `profit` = order profit − day salaries − fuel; also `fuel`, `fuelLitres`, `fuelFills`, `daySalary`, `salaryDays`, `orderProfit`.
- **Tax (GST %) is only on yarn, never transport.** Two-way: on our bill to the party (not profit). One-way: on the yarn the party pays the mill directly — shown in the yarn payment (Pending / Paid per drop), not in our accounts. The **mill** pays the **commission**: debited to the mill's account, never on the party's bill.
- **Ledgers:** party is debited each drop's bill + tax; mill is credited the yarn value (two-way) and debited the commission; driver is credited day salary (+ older trip salary) + loading; petrol bunk is credited fuel. Cancelled orders are ignored everywhere.

Tests: `scripts/smoke-test.sh`, `scripts/orders-test.py`, `scripts/accounts-test.py`, `scripts/features-test.py`, `scripts/tax-test.py`, `scripts/bundle-test.py`, `scripts/yarn-test.py`, `scripts/trip-test.py`, `scripts/hide-test.py` (pass the production URL to test production).

## Notifications

Pop-up notifications are stored in D1 and fetched by the app: every minute while it's open,
and about every 15 minutes in the background (Android WorkManager). No Firebase needed.

```bash
./scripts/admin.sh notify "Title" "Message"                 # every device
./scripts/admin.sh notify "Title" "Message" 9876543210      # one user (shown when their app checks in)
./scripts/admin.sh list-notifications
```

Publishing a release automatically sends an "update available" notification.

## Releasing a new app version

From `app/`: `./tool/release_android.sh "What's new" [--mandatory]`. See `app/README.md`.

## Commands

```bash
npm install
npm run db:migrate:local && npm run dev   # http://localhost:8787 (secrets in .dev.vars)
./scripts/smoke-test.sh                   # 34 end-to-end checks (pass the prod URL to test production)
python3 scripts/admin-test.py            # admin console API + backups (pass the prod URL for production)
npm run db:migrate:remote                 # apply migrations to production D1
npm run deploy                            # deploy to Cloudflare
npm run types                             # regenerate binding types after editing wrangler.jsonc
```
