# Sales Agile Monitoring

Sales Agile Monitoring is a multi-role Flutter + Firebase app for field sales operations. It combines daily route capture, team map monitoring, Agile target setting, Agile performance submissions, and superuser administration in one codebase.

## Overview

The app supports six roles across Android and Web:

- **Salesman (Android — Single Branch)** — capture first and last calls with biometric selfie guidance, view Today's Target (Productive Calls & STT), intercept/import SFA PDF invoices with multi-UOM Item Masterdata lookup and active-call SI protection, track daily transactions with automatic Sales Invoice (SI) booklet series numbering and live page voiding, and submit daily Agile actuals.
- **Encoder (Web — Single Branch)** — access the dedicated Encoder Portal to configure Sales Invoice (SI) booklets (including release/retrieval sub-ranges), review assigned salesmen's transactions (within the same branch), weekly **Transactions BI Analytics**, and itemized invoices, manually encode transactions for unapproved/new customer accounts, perform Bulk Edit SI re-sequencing, SI overwrites, and void/un-void cascades, and export Excel reports with SI series tracking.
- **Supervisor (Web — Multi-Branch)** — monitor directly assigned active salesmen within their assigned branch(es), review routes on the map, inspect weekly calls grids, review transactions and weekly **Transactions BI Analytics**, set daily Agile targets, and compare targets vs actuals.
- **Manager (Web — Multi-Branch)** — oversee active supervisors and salesmen across their assigned branch(es) across Home, Map, Transactions, weekly **Transactions BI Analytics**, Agile summaries, Team View, and Calls View.
- **Admin (Web — Multi-Branch, assigned by Superuser)** — near-Superuser operational management strictly scoped to their Superuser-assigned branch(es). Can manage users, branch assignments (within their branches), Salesmen Reference Codes, Transactions, Analytics, Agile, and Database Management (including Transaction Validation & Masterdata), with **Superuser approval required** for **Create User**, **Delete User**, and **Delete Saved Images**, and **App Version** reserved exclusively for Superusers.
- **Superuser (Web — Exempted / All Branches)** — company-wide visibility across all branches and unassigned users, creates/edits branches and assigns branches to Admins, reviews and executes **Superuser Approval Requests**, manages users (including profile photos, classifications, assignments, DMS reference codes, and SI booklets), reconciles DMS data via **Transaction Validation**, uploads Masterdata (`Item`, `Customer`, `Geo`), manages **App Version**, and archives/cleans saved call images.

Company-aware behavior is enforced across startup branding and user management:

- Each user profile carries `company_ID`.
- Splash screen and launch loading curtain use the `logo` and `tagline` from the matching `company_ID` document.
- Supervisor and superuser views are scoped to salesmen in the same `company_ID`.
- New users created by superusers inherit the creator's `company_ID`.

## Main Features

### Salesman

- Email/password authentication with Android-only role enforcement.
- **Modern Field Dashboard (Calls tab)** for first-call and last-call capture, route progress, salesman classification badges (`Booking`, `Van Ex-Truck`), and **Today's Target** card showing daily Productive Calls & STT targets (with live actual vs target progress for Van Ex-Truck salesmen).
- **Biometric Selfie Capture UI** with circular face alignment ring, sweeping auto-capture countdown arc, Screen Fill Light, and bottom shutter controls.
- GPS-tagged photo capture with overlay details and QR map link.
- **Transactions tab** with:
  - Android SFA PDF Invoice Interceptor (`PdfInvoiceExtractor`) supporting multi-UOM products (`Case` / `Subcase` / `Piece`), wrapped descriptions, cross-page multi-UOM carryover, and company **Item Masterdata** description lookup (locally cached, max 1 read/day).
  - **Active-Call Guard**: prevents SI number consumption when no active call exists and prompts the salesman to make a First Call first.
  - **Manual PDF Import (Preview-Only Mode)** for safely inspecting SFA PDFs without consuming SI numbers.
  - Automatic **Sales Invoice (SI) Booklet Series** numbering (offline-capable across multiple booklets from smallest to highest) and live **Void Page** shifting.
  - Strictly **9-row BIR Sales Invoice layout** with vertically merged `Item Description` across consecutive UOM lines of the same product in both the in-app viewer and generated Daily PDFs.
- Firebase Storage upload plus Firestore route persistence.
- Checkpoint capture during the workday.
- Retake request and approval flow for call images.
- Agile tab for daily submission of:
  - total calls
  - productive calls
  - STT actual sale
- Validation that prevents invalid Agile submissions and locks finalized entries.
- **Feeds tab** — real-time timeline of active announcements from supervisors and superusers.
  - Tap any card to open a focused dim-overlay view.
  - Heart (like) button to react to announcements (one-way; cannot unlike).

### Supervisor

- Home tab showing assigned salesmen and latest call status for the selected day.
- Weekly tabular **Calls Grid** view with month/week filtering, sortable headers, and formatted Excel export.
- Map tab with date-based filtering of team routes, interactive markers, and route/transaction detail previews.
- Road-aware polylines with cached fallback behavior for offline or failed route resolution.
- Transactions review with itemized invoice lightbox, daily PDF export, and a **Transactions ↔ Analytics** BI view for weekly KPIs, Barangay hotspot maps, and per-salesman Call/STT/Productive Call grids.
- Agile tab for daily target management per salesman:
  - productive calls target
  - STT target
- Historical Agile review by date with compact and wide card layouts.
- **Announcements tab** — create, edit, and delete announcements with optional image attachments.
  - Images are compressed before upload (max 1280 px, JPEG quality 35).
  - Audience targeting: own team only, or all staff.
- **Feeds tab** — same timeline view as salesman, with two-way heart toggle.

### Manager & Encoder

- **Manager** — company-scoped dashboard for reviewing team summaries, maps, transactions, and Agile performance.
- **Encoder** — dedicated Web Encoder Portal displaying assigned salesmen's transactions and itemized SFA invoices, plus:
  - **Manual Transactions (`+ Add`) & Excel Transaction Import (`Import Excel`)**:
    - Manually encode transactions for new/unapproved customer accounts with custom Registered Name, Address, optional TIN, dedicated Item Masterdata search with read-only `CS`/`SC`/`PC` pricing, auto-grouping (`CS → SC → PC`), manual SI booklet picker, and Edit/Delete (releasing assigned SI numbers atomically).
    - Bulk import raw SFA support ticket transactions per salesman via Excel/CSV with a downloadable 2-sheet `.xlsx` template (including sample multi-UOM rows and column guide), smart Item Masterdata description & `CS`/`SC`/`PC` price auto-fill, automatic duplicate Invoice Code skipping, optional `SI No.` booklet validation, pre-import preview, and `Imported` badge with Edit/Delete support.
  - **SI Booklet Management, Custody Sub-Ranges & Transfers**: Configure one or more Sales Invoice booklets (first page to last page, preserving leading zeros) per assigned salesman with atomic company-wide overlap prevention, **Release / Retrieve / Re-Release** custody cycle tracking, **Transfer / Reassign Booklet** (supporting unused direct moves, Full Reassign with wrong-SI stripping, and Custody Handoff of remaining unused pages), **Strip SIs & Delete** for typo/cross-encoder recovery, and **3-sheet SI Booklet Excel Export** (`Sub-Ranges`, `Booklet Summary`, `Voided SIs`).
  - **Bulk Edit SI & SI Overwrites**: Re-sequence transactions oldest-to-newest across booklets with per-transaction voids, or remove/manually adjust SI numbers on individual transactions without cascading.
  - **SI Preview & Void / Un-Void Cascades**: Inspect `SI No.` on every 9-row merged invoice page, mark voided pages or un-void mistakes with a Before → After chronological cascade diff preview.
  - **Excel Export with SI Series**: Exports `SI Series` (e.g., `1223456-461` or `123456-458,123460-461`) and `Voided SI` in `Transactions Summary`, plus per-page `SI Series` in `Itemized Details` (kept unmerged per UOM line).

### Superuser & Admin

- **Responsive Home, Agile, Team Preview & Calls View Cards**: Modern elevated SaaS card system (`DashboardCardTheme`) with responsive Desktop & Mobile breakpoints, avatars, color-coded KPI pills, Agile target achievement progress bars, and preserved **Wide / Compact** and **Cards / Grid** toggles.
- **Active-Only Dashboard Filtering**: Inactive users are automatically hidden from dashboards and performance pages (Home, Map, Transactions, Analytics, Agile, Calls View, Encoder Overview) and shown only in **Manage Users** and **Team View**.
- **User Management (`+` Full-Screen Dim Action Menu)**:
  - **Add / Edit User**: Redesigned responsive section-card modal supporting role selection, dynamic single-branch / multi-branch / exempted assignment, salesman classification, DMS Reference Code validation, and Admin approval submission.
  - **Branch Management**: Two-tab dialog for creating/editing company branches (Superuser) and assigning Single-Branch (`Salesman`, `Encoder`), Multi-Branch (`Admin`, `Manager`, `Supervisor`), and Exempted (`Superuser`) access with strict upward branch visibility across all upper roles.
  - **Salesmen Reference Code Management**: Searchable, branch-filterable bulk editor with live duplicate checking, batch Firestore save, and Excel/CSV template + bulk import. Operational pages, modals, and Excel exports display each salesman's DMS Reference Code instead of raw email (falling back to email prefix when unset), while User Management displays both code badge and login email.
  - Profile photo upload with interactive circular crop dialog and automatic 512×512 JPEG compression (≤ 150 KB), account activation/deactivation, credential updates via Cloud Functions, and automatic `company_ID` inheritance.
- **Superuser Approval Requests Center**: Live sidebar badge and inline pending banners in User Management and Database Management. Admins submit requests for **Create User** (Superuser sets initial password upon Approve & Execute — zero plaintext passwords stored in Firestore), **Delete User**, and **Delete Saved Images** (branch-scoped), with full Pending/History tracking and Cancel/Reject notes.
- **Database Management & Transaction Validation (DMS Reconciliation)**:
  - Card 1–2: Date/range Saved Call Images archive (ZIP + Excel) and cleanup (gated by Superuser approval for Admins).
  - Card 3–5: **Item Masterdata** (5-column `CS`/`SC`/`PC`), **Customer Reference Data**, and **Geo Hierarchy Data** uploads with templates and viewers.
  - Card 6 (**Transaction Validation**): Independent Single Date / Date Range picker, Branch filter, All / Multi-select Salesmen picker (with `Include Booking` toggle), 2-sheet Excel export with `Salesman Code` and `Branch` columns for DMS comparison, and **Import Missing Transactions** — supports **Bulk Multi-Salesman Excel/CSV Import** that automatically routes each row to the matching salesman and route date via `Salesman Code` (matching DMS Reference Code or email prefix) and `Invoice Date`, with a downloadable 2-sheet bulk `.xlsx` template, per-salesman duplicate Invoice Code skipping, expandable per-salesman preview, atomic per-salesman commit, plus a 1-click switch to Single-Salesman mode.
- **App Version & Sales Invoice Settings** (Superuser-only): Redesigned responsive two-column configuration center managing **Automated OTA Updates** (latest Android APK version + download URL with live validation) and **Sales Invoice (SI) Item Lines Configuration** (company default fallback + per-branch BIR SI line limits, e.g., Aurora `KEA` = 10 lines/page and Nueva Ecija `KNE` = 9 lines/page, with live BIR sheet preview). Applies automatically to Android SFA capture (with offline cross-isolate caching), Manual Transactions, Single/Bulk Excel Imports, Invoice Viewers, and Daily PDFs while preserving historical invoices intact.
- **Manual Transactions & Excel Import**: Full create, bulk Excel/CSV import, edit, and delete support alongside Encoders.
- **Announcements & Feeds**: Full announcement management across teams and global timeline with two-way heart toggle.

## App Flowchart

```mermaid
flowchart TD
    A([App Launch]) --> B[Splash Screen]
    B --> C{Device\nActivated?}
    C -- No --> D[Activation Screen]
    D --> C
    C -- Yes --> E{User\nAuthenticated?}
    E -- No --> F[Login Screen]
    F --> G{Login\nSuccess?}
    G -- No --> F
    G -- Yes --> H{Role?}
    E -- Yes --> H

    H -- Salesman --> SAL
    H -- Supervisor --> SUP
    H -- Superuser --> SU

    subgraph SAL [Salesman]
        direction TB
        SAL_TABS[Tabs: Calls · Agile · Feeds]
        SAL_TABS --> SAL_CALLS[Calls Tab]
        SAL_TABS --> SAL_AGILE[Agile Tab]

        SAL_CALLS --> SAL_FC[Capture First Call]
        SAL_FC --> SAL_CAM1[Camera Screen]
        SAL_CAM1 --> SAL_STAMP1[Stamp Photo\nGPS · QR · Date]
        SAL_STAMP1 --> SAL_UP1[(Firebase Storage\n+ Firestore Route)]

        SAL_CALLS --> SAL_CP[Capture Checkpoints\nevery 30 min / 500 m]
        SAL_CP --> SAL_UP1

        SAL_CALLS --> SAL_LC[Capture Last Call]
        SAL_LC --> SAL_CAM2[Camera Screen]
        SAL_CAM2 --> SAL_STAMP2[Stamp Photo\nGPS · QR · Date]
        SAL_STAMP2 --> SAL_UP1

        SAL_CALLS --> SAL_RT[Request Retake]
        SAL_RT --> SAL_RTA{Approved?}
        SAL_RTA -- Yes --> SAL_CAM1

        SAL_AGILE --> SAL_FORM[Fill Actuals\nTotal Calls · Productive · STT]
        SAL_FORM --> SAL_LOCK{Submit &\nLock Entry}
        SAL_LOCK --> SAL_FS[(agile_submissions)]
    end

    subgraph SUP [Supervisor]
        direction TB
        SUP_TABS[Tabs: Home · Map · Agile · Feeds · Announcements]
        SUP_TABS --> SUP_HOME[Home Tab]
        SUP_TABS --> SUP_MAP[Map Tab]
        SUP_TABS --> SUP_AGILE[Agile Tab]

        SUP_HOME --> SUP_DATE[Date Selector]
        SUP_DATE --> SUP_CARDS[Salesman Summary Cards\nlast call status]

        SUP_MAP --> SUP_MDATE[Date Selector]
        SUP_MDATE --> SUP_POLY[Road-aware Polylines\n+ Cached Fallback]
        SUP_POLY --> SUP_MARKER[Tap Marker]
        SUP_MARKER --> SUP_DETAIL[Route Detail Dialog\ncall images · timestamps]

        SUP_AGILE --> SUP_ADATE[Date Selector]
        SUP_ADATE --> SUP_TGT[Set Targets\nProductive Calls · STT]
        SUP_TGT --> SUP_TFS[(agile_targets)]
        SUP_ADATE --> SUP_ACT[View Actuals vs Targets\nCompact / Wide Cards]
    end

    subgraph SU [Superuser]
        direction TB
        SU_TABS[Tabs: Home · Map · Agile · Feeds · Users · Announcements]
        SU_TABS --> SU_HOME[Home Tab]
        SU_TABS --> SU_MAP[Map Tab]
        SU_TABS --> SU_AGILE[Agile Tab]
        SU_TABS --> SU_USERS[User Management]

        SU_HOME --> SU_DATE[Date Selector]
        SU_DATE --> SU_CARDS[Supervisor Summary Cards]
        SU_CARDS --> SU_PREVIEW[Team Preview Screen\nper-salesman detail]

        SU_MAP --> SU_MDATE[Date Selector]
        SU_MDATE --> SU_ALLROUTES[All Team Routes\nGlobal Map View]
        SU_ALLROUTES --> SU_ARCHIVE[Archive Export\nDate Range → Excel]

        SU_AGILE --> SU_ADATE[Date Selector]
        SU_ADATE --> SU_ROLLUP[Supervisor Rollup\nTargets vs Actuals]

        SU_USERS --> SU_CREATE[Create User]
        SU_USERS --> SU_EDIT[Edit / Reassign User]
        SU_USERS --> SU_TOGGLE[Activate / Deactivate]
        SU_USERS --> SU_DELETE[Delete User]
        SU_USERS --> SU_CREDS[Update Credentials\nvia Cloud Functions]
    end
```

## Tech Stack

| Category | Packages |
|---|---|
| Framework | Flutter (Dart SDK ^3.11.4) |
| Auth & Backend | `firebase_auth`, `cloud_firestore`, `firebase_storage`, `cloud_functions`, `firebase_core` |
| State Management | `provider` |
| Maps | `flutter_map`, `latlong2` |
| Location | `geolocator` |
| Camera & Vision | `camera`, `google_mlkit_face_detection`, `image_picker`, `image` |
| Networking | `http`, `dio` |
| Export & Files | `archive`, `excel`, `saver_gallery`, `path_provider` |
| UI & Utils | `intl`, `uuid`, `qr`, `cached_network_image`, `url_launcher`, `android_intent_plus` |

## App Structure

```
lib/
  app_router.dart
  main.dart
  constants/
  models/
  providers/
  screens/
    encoder/
    manager/
    salesman/
    supervisor/
    superuser/
  services/
  widgets/
functions/
firestore.rules
storage.rules
```

## Key Screens

### Salesman

- **Calls** — first/last call workflow, checkpoint capture, and route image upload.
- **Agile** — daily form submission after call completion.
- **Feeds** — announcement timeline with heart reactions (like only).

### Supervisor

- **Home** — assigned salesmen summary cards.
- **Map** — route visualization and call inspection.
- **Agile** — target input and actual comparison by salesman and date.
- **Feeds** — announcement timeline with heart reactions.
- **Announcements** — create, edit, and delete announcements with image attachments.

### Superuser

- **Home** — supervisor team overview.
- **Map** — global route operations view and archive action.
- **Agile** — supervisor-level performance overview.
- **Feeds** — global announcement timeline with heart reactions.
- **User Management** — account lifecycle and role assignment.
- **Announcements** — full announcement management across all teams.

## Firestore Collections

| Collection | Description |
|---|---|
| `users` | User profiles, roles (`salesman`, `encoder`, `supervisor`, `manager`, `admin`, `superuser`), `branchId`/`branchIds`, `salesmanRefCode`, and supervisor/encoder assignments |
| `branches` | Per-company branch definitions (`name`, optional `code`, `active`, `company_ID`) used for single-branch and multi-branch visibility scoping |
| `approval_requests` | Superuser approval queue (`create_user`, `delete_user`, `delete_saved_images`) submitted by branch-scoped Admins with status, requester/resolver metadata, and execution summaries |
| `routes` | Daily route documents with call images, checkpoints, and captured/manual transactions (including `pageSiNumbers`, `voidedSiEntries`, and lightweight `hasFirstCall: false` docs for manual transactions) |
| `item_masterdata` | Consolidated per-company Item Masterdata (`item_masterdata/{companyId}`) storing `code`, `description`, and `CS`/`SC`/`PC` prices in a single compact document (1 Firestore read/day on mobile) |
| `customer_masterdata` | Consolidated per-company Customer Reference Data (`customer_masterdata/{companyId}`, auto-chunked only if > 700 KB) storing `Customer Code`, `Customer Name`, `Address`, `Barangay`, `City`, `Province`, and `TIN` for exact Analytics lookup |
| `geo_hierarchy` | Consolidated per-company Geo Hierarchy Data (`geo_hierarchy/{companyId}`, auto-chunked only if > 700 KB) storing `Province`, `City`, `Barangay`, and `ZIP Code` for uniform location normalization and manual-customer address parsing |
| `si_booklets` | Per-salesman consolidated SI booklet series state (`si_booklets/{salesmanId}`), pointers, custody sub-ranges, released gaps, and recent void logs |
| `si_booklet_registry` | Lightweight per-company booklet range index (`si_booklet_registry/{companyId}`) for atomic overlap checks |
| `agile_targets` | Daily supervisor-entered targets per salesman |
| `agile_submissions` | Daily salesman-entered actuals and submission status |
| `announcements` | Active announcements with audience, schedule, and optional image URL |
| `announcements/{id}/likes` | Per-user like records for announcement reactions |
| `company_ID` | Company metadata used for branding (`logo`, `tagline`) and company grouping |

## Security Model

- Authenticated users can read only the data relevant to their role and branch assignment.
- Hierarchical branch scoping ensures users assigned to a branch appear only to upper roles sharing that branch (`Salesman`/`Encoder`: 1 branch; `Supervisor`/`Manager`/`Admin`: 1 or more branches; `Superuser`: exempted company-wide).
- `Admin` users can edit non-Superuser/non-Admin accounts within their Superuser-assigned branch(es), while direct user creation, user deletion, saved image deletion, branch creation, and App Version updates remain restricted to `Superuser` (with Admin actions routed through `approval_requests`).
- Transactions and routes are accessible to Superusers/Admins, Managers, Supervisors, and Encoders according to company and assignment scope.
- Encoders can create lightweight transaction-only route documents (`hasFirstCall: false, hasLastCall: false`) and update `transactions` for their assigned salesmen without altering call check-in records.
- Supervisors can manage targets for their own team.
- Salesmen can submit only their own Agile actuals.
- Superusers have full access for administration and archive workflows.
- Company branding documents are readable by signed-in users.
- Company-based user queries are restricted by matching `company_ID` in app logic.

See `firestore.rules` and `storage.rules` for the current rule set.

## Firebase Rules Deployment

When updating Firestore access behavior (for example, adding read access for `company_ID`), deploy rules after editing:

```
firebase deploy --only firestore:rules
```

If rules are not deployed, startup branding may stay on fallback values even when Firestore data exists.

## Troubleshooting

- Branding still shows default logo/tagline:
  - Confirm user document contains `company_ID`.
  - Confirm `company_ID/{id}` document has `logo` and `tagline`.
  - Confirm Firestore rules for `company_ID` are deployed.
- Firestore connectivity warnings on Android:
  - Ensure device has stable internet.
  - If logs show "Could not reach Cloud Firestore backend", app may run in offline mode and defer remote branding refresh.
- Permission-denied warnings:
  - Re-check `users` and `company_ID` rules in Firestore.
  - Verify signed-in account role and ownership constraints.

## Getting Started

### Prerequisites

- Flutter SDK installed
- Firebase project configured
- FlutterFire CLI installed

### Install

```
flutter pub get
```

### Configure Firebase

```
flutterfire configure
```

Confirm these files are in place before running:

- `lib/firebase_options.dart`
- `android/app/google-services.json`
- platform Firebase config files generated by FlutterFire

### Run the app

```
flutter run
```

Useful targets:

```
flutter run -d android
flutter run -d chrome
flutter build apk --split-per-abi
flutter build web --release
```

> **Note:** `flutter build apk --split-per-abi` generates three smaller, architecture-specific release APKs (`armeabi-v7a`, `arm64-v8a`, `x86_64`) in `build/app/outputs/flutter-apk/`.

## Setup Notes

- Firebase setup instructions: `FIREBASE_SETUP.md`
- Quick setup checklist: `SETUP_CHECKLIST.md`
- Architecture notes: `ARCHITECTURE.md`
- Implementation notes: `IMPLEMENTATION_GUIDE.md`

## Highlights

- Role-based routing from a shared login flow.
- Animated auth transition overlay.
- Responsive card layouts for supervisor and superuser dashboards.
- Historical date selectors across Home, Map, and Agile reporting flows.
- Stamped route images with QR shortcuts to map coordinates.
- Firestore-backed Agile targets and submissions.
- Archive export support for route data.

## Development

```
flutter analyze
flutter test
flutter build apk
```

## Changelog

### v3.2.0 — December 10, 2026

- **Transaction Validation (DMS Reconciliation) in Database Management**:
  - Added self-contained **Card 6: Transaction Validation** in `DatabaseManagementScreen` (`TransactionValidationCard`) with its own Single Date / Date Range selector, Branch filter, All / Multi-select Salesmen picker (defaulting to Van Ex-Truck with an `Include Booking` toggle), and live summary chips.
  - Exports a 2-sheet Excel workbook (`Transactions Summary` + `Itemized Details`) with **Salesman Code** (DMS Reference Code) and **Branch** columns for side-by-side DMS comparison.
  - Added **Import Missing Transactions** workflow allowing users to pick the target Route Date and Salesman (searchable by Name or Ref Code) and launch the Excel/CSV import preview & atomic commit dialog with automatic duplicate Invoice Code skipping.
- **New `Admin` Role & Superuser Approval Workflow**:
  - Added `UserRole.admin` across Flutter routing, Auth, Firestore rules, and Cloud Functions (`adminUpdateUserCredentials`). Admins are branch-restricted (multi-branch assigned by Superuser) and do not see **App Version** (Superuser-only).
  - Built the **Superuser Approval Requests** queue (`approval_requests` collection + `ApprovalRequestsDialog` + live sidebar badge + inline banners in User Management and Database Management). Admin **Create User** (Superuser sets initial password on approval — no plaintext passwords stored in Firestore), **Delete User**, and branch-scoped **Delete Saved Images** requests all execute upon Superuser approval.
- **User Management `+` Action Menu, Branch Management & Salesmen Reference Code Management**:
  - Upgraded the `+` FAB in `UserManagementScreen` to open a full-screen dimmed overlay menu (`showGeneralDialog`) with 3 actions: **Add User** (redesigned responsive `UserFormDialog`), **Branch Management** (`BranchManagementDialog`), and **Salesmen Reference Code Management** (`SalesmanRefCodeDialog`).
  - Implemented strict hierarchical **Branch Users Visibility** (`BranchScopeHelper` + `BranchFilterDropdown`): Single-Branch (`Salesman`, `Encoder`), Multi-Branch (`Admin`, `Manager`, `Supervisor`), and Exempted (`Superuser`) across Home, Map, Transactions, Analytics, Agile, Team Preview, Calls View, Encoder Overview, User Management, and Database Management.
  - Replaced salesman emails with **Salesman Reference Codes** (`displaySalesmanCode`, falling back to email prefix) across operational screens, modals, and Excel exports while retaining login email alongside the code badge in User Management.
- **Responsive Card Redesign & Active-Only Dashboard Visibility**:
  - Created `DashboardCardTheme` and redesigned Home, Agile, Team Preview, Calls View, and Supervisor Home/Agile cards with a modern elevated SaaS layout, avatars, color-coded KPI pills, Agile progress bars, and responsive Desktop/Mobile viewport grids while preserving Wide/Compact and Cards/Grid toggles.
  - Filtered inactive users out of all dashboards and performance views (`activeOnly: true`), keeping them visible only in **Manage Users** and **Team View**.

### v3.1.2 — December 8, 2026

- **Offline Data Rescue & Chunked Checkpoint Upload (Android — Fixes #6)**:
  - Added durable, OS-file-locked offline storage (`OfflineRescueStorageService` in `appDocs/offline_sync/`) shared across Main UI, Background Service, and PDF Invoice Overlay isolates (survives Android "Clear Cache" and auto-migrates legacy `SharedPreferences` queues).
  - Built `OfflineRescueSyncService` to verify real HTTP 204 connectivity and Firebase Auth readiness before Firestore writes, reconcile server `routeId` by `(salesmanId, date)`, compact stationary `<15m` checkpoint dwells (preserving arrival & departure timestamps), upload checkpoints in chunks (`35` per write with adaptive halving `35 → 15 → 5 → 1` and per-chunk persistence), preserve pending calls even if a local photo is missing, and sync in strict order: **First Call → Checkpoints → Transactions → Last Call**.
  - Added full **Offline Last Call** capture ("Continue Offline" and "Save Offline" upload fallback), prominent **Pending Offline Data** banner and live **Offline Data Rescue** modal sheet on `SalesmanHomeScreen`, `"Saved Offline • Pending Upload"` chips on First/Last Call timeline cards, automatic reconnect rescue, non-destructive Troubleshooting/Debug rescue, and **Export Backup (JSON)** + **Reset Sync Lock** in Debug Dashboard.
- **Offline Active-Call Fix & Hostile-Network Survivability Hardening**:
  - Fixed offline First Call recognition across Main, Background, and PDF Overlay isolates (`hasActiveCallForDate` now enforces the strict First Call → Last Call window using durable local sessions), fixed `_saveActiveFirstCallCache()` `DateTime` JSON crash, prevented empty Firestore offline cache from wiping today's active call, and prevented offline pull-to-refresh from clearing `AuthProvider.currentUser`.
  - Preserved local activation during transient Cloud Functions outages (`deadline-exceeded`, `internal`, `unknown`, `aborted`) within the 20-day offline grace window; deferred OTA `ForceUpdateScreen` on cold boot while an active call or pending offline data exists; made FCM push binding non-fatal; parallelized HTTP 204 connectivity probes (`12s → 3s`); eliminated offline SFA PDF overlay stalls; added tiered indoor/rural GPS acquisition (`high → medium → recent lastKnown`) with 150m offline accuracy tolerance; protected cached `companyId`, active tracking, and pending call photos during post-update cleanup; capped data-usage telemetry to top 15 apps; and made the Booking Agile card offline-resilient.

### v3.1.1 — December 3, 2026

- **Multi-UOM SFA PDF Parsing Fix**:
  - Refactored `PdfInvoiceExtractor.kt` to anchor on left-column `PRODUCT CODE` blocks + UOM hierarchy (`Case > Subcase > Piece`), ensuring multi-UOM items are never dropped or misaligned and every UOM sub-row carries its exact product code for Item Masterdata lookup.
  - Fixed middle-row wrapped description handling, added cross-page multi-UOM carryover across SFA PDF page breaks, tightened code-column boundary detection, added wrapped `Customer Name` parsing, and added cold-start `company_ID` fallback in `ItemMasterdataService`.
- **Merged 9-Row BIR Invoice Layout**:
  - Updated `InvoicePaginator`, `SalesInvoiceViewer`, and `DailyInvoicePdfService` to visually merge ONLY the `Item Description` cell across consecutive UOM lines of the same product while strictly retaining 9 physical lines per page (`No.` 1–9, separate `QTY`, `U-Price`, `Amount`).
  - Splits cleanly across page boundaries (re-displaying the item description on Page 2) while keeping Excel `Itemized Details` exports unmerged per UOM line.
- **5-Column Item Masterdata Pricing (`CS`, `SC`, `PC`)**:
  - Extended Item Masterdata Excel/CSV import, downloadable `.xlsx` template, compact single-document storage, and Database Management dialogs to support `CS`, `SC`, and `PC` unit prices (backward-compatible with 2-column files).
- **Manual Transactions (Superuser & Encoder)**:
  - Added `+ Add` button in the Transactions counter header to manually encode transactions for unapproved or new customer accounts (custom Registered Name, Address, optional TIN, dedicated Item Masterdata search with read-only `CS`/`SC`/`PC` pricing, auto-grouping `CS → SC → PC`, manual SI booklet picker, and Edit/Delete with atomic SI release).
  - Updated `firestore.rules` to allow Encoders to create lightweight transaction-only route docs (`hasFirstCall: false, hasLastCall: false`) and edit/delete manual transactions safely.
- **Excel Transaction Import (Web — December 4, 2026)**:
  - Added `Import Excel` button alongside `+ Add` in `WebTransactionsPage` for Superusers and Encoders with a downloadable 2-sheet `.xlsx` template (`Transactions Import` + `Instructions`).
  - Supports `.xlsx` and `.csv` bulk import per selected salesman with Item Masterdata description/price auto-fill, exact SFA price/rounding preservation, multi-UOM grouping (`CS → SC → PC`), automatic duplicate skipping by `(routeDate, invoiceCode)`, optional `SI No.` booklet validation, pre-import preview, and `Imported` badge with Edit/Delete + atomic SI release.
  - 100% backward-compatible with `v3.1.1` Android APKs (Web-only deployment, no APK reinstall required).

- **SI Booklet Transfer / Reassign & Strip-and-Delete (Web — December 4, 2026)**:
  - Added **Transfer / Reassign Booklet** inside `SiBookletManagerDialog` supporting unused direct transfer, **Full Reassign (Misassigned by Mistake)** with cross-date affected-transactions preview & wrong-SI stripping, and **Transfer Remaining Pages (Custody Handoff)** capping the source booklet while moving unused pages to the target salesman.
  - Added guarded **Strip SIs & Delete** for used/typo or cross-encoder misassigned booklets with full preview before atomic commit.
  - 100% Web-only & backward-compatible with `v3.1.1` Android APKs (revisions bump automatically on both salesmen's booklets).

- **Transactions BI Analytics Page & Avatars (Web — December 5–8, 2026)**:
  - Dedicated **`Analytics`** side-menu item placed directly under **`Transactions`** for all Web roles (`Superuser`, `Manager`, `Supervisor`, `Encoder`), automatically scoped to each role's covered salesmen.
  - Added salesman profile avatars (`UserAvatar`) to both the selection cards and transaction list header in `WebTransactionsPage`, and beside the active scope in `WebAnalyticsPage` (Salesman avatar for single salesman, Supervisor avatar for Team view, no avatar for All Salesmen).
  - Full-width Week-on-Week BI layout matching the Sun–Sat Calls View calendar (with working days capped at **6 / week** while still displaying Sunday overtime when logged):
    - **Interactive Salesman & Team Selector Modal**: 2-column selector modal with searchable single-column Salesman cards (with avatars, live weekly sales, prod. calls, and STT % badges) on the left, Supervisor Team selector cards (with supervisor avatars) on the right, plus live **Filters** (`All`, `With Sales`, `With No Sales`, `Hit STT Target ≥100%`, `Below STT Target`) and **Sort** (`Highest to Lowest Sales`, `Lowest to Highest Sales`, `Most Productive Calls`, `Least Productive Calls`) slicers applied to both the modal and multi-salesman dashboard grids; Month & Week selectors and unified **`Export ▾`** menu offering **GC-ready PNG Image**, **Landscape A4 Vector PDF** (with embedded live Map Analysis snapshot and auto-paginated grids), and **3-sheet BI Excel** (`BI Summary`, `Weekly Grids`, `Barangay Breakdown`).
    - **Left 2×3 KPI Cards**: Total Weekly Sales, Average Daily Sales (capped at 6 working days), Total Weekly Customers, Average Daily Customers, Total SI Booklet Used (via 1-doc `si_booklet_registry`), and Total Numbers of SI Page Used (assigned + voided).
    - **Center Map Analysis (`flutter_map`)**: Individual clickable transaction geo-pins overlaid with proportional Barangay hotspot circles and ranked `#1, #2, #3...` badges (toggleable **By Sales** / **By Prod. Calls**), powered by an offline local Philippine address parser (`PhAddressParser`) with zero paid geocoding APIs.
    - **Right 2×3 Highlight Cards & Interactive Drill-Down Explorer**: Highest City / Sale, Highest Barangay / Sale, and Highest Customer / Sale — clicking any card (or `"View all N →"` on a Map Barangay popup) opens a searchable, sortable 3-tab **City → Barangay → Customer** drill-down explorer showing which Barangays and Customers belong to each City and Barangay (with Customer Code, TIN, Sales, Invoices, Salesman, and resolution badge).
    - **Customer Reference & Geo Hierarchy Integration (Database Management)**: Added Cards 4 & 5 in `DatabaseManagementScreen` to upload **Customer Reference Data** (7 columns: `Customer Code, Customer Name, Address, Barangay, City, Province, TIN`) and **Geo Hierarchy Data** (4 columns: `Province, City, Barangay, ZIP Code`) with downloadable `.xlsx` templates, preview dialogs, searchable viewers, and compact bucket-array storage (`customer_masterdata`, `geo_hierarchy`). Existing SFA customers match directly to Customer Reference Data while manual/unlisted customers resolve uniformly against Geo Hierarchy Data.
    - **Bottom 3 Weekly Grids (Sun–Sat + Total)**: `First Call and Last Call` (with `Completed: X / 6`), `STT (Actual vs Target)`, and `PRODUCTIVE CALLS (Actual vs Target)` per active salesman (with Team Total rows in multi-salesman views).
  - Spark Free-Tier optimized: 0 Firestore writes, in-memory per-week session caching (switching salesmen, teams, or map modes within the same week costs 0 additional reads), and 100% backward-compatible with `v3.1.1` Android APKs.

### v3.0.1 — December 2, 2026

- **Today's Target Display for Salesmen**: Added `SalesmanDailyTargetCard` on the salesman dashboard showing daily Productive Calls & STT targets (plus live actual vs target progress for Van Ex-Truck salesmen).
- **Item Masterdata Lookup**: Added company-scoped `item_masterdata/{companyId}` upload/template in Database Management and daily-cached description lookup during SFA invoice parsing.
- **SI Booklet Overwrite, Bulk Edit & Custody Tracking**:
  - Added **Bulk Edit SI** modal for oldest-to-newest re-sequencing across booklets with per-transaction voids.
  - Added **Remove SI** and **Manual Adjust SI** overwrite controls without cascading.
  - Added booklet **Release / Retrieval / Re-Release** sub-range tracking and **3-sheet SI Booklet Excel Export**.
- **Active-Call Guard & Preview-Only PDF Import**:
  - Blocked SI number consumption when no active call exists and added a clear prompt to make a First Call first.
  - Added Preview-Only mode for manual PDF imports.
- **Firestore Rules Fixes**: Fixed `routes` collection `whereIn` list query permissions for Encoders and Supervisors.

### v3.0.0 — November 25, 2026

- **Transactions & SFA PDF Invoice Interceptor**: Enabled full Transactions feature for salesmen and re-enabled Android PDF invoice interception for automatic parsing and cloud sync.
- **Redesigned Salesman Calls & Selfie Capture UI**:
  - Upgraded the Calls page to a Modern Field Dashboard layout with route progress timeline and salesman classification badges.
  - Redesigned the Selfie Capture screen with a circular biometric alignment ring, sweeping countdown arc, Screen Fill Light toggle, and bottom shutter button.
- **Profile Image Management**:
  - Added admin/superuser profile picture uploads in Manage Users with an interactive circular crop dialog and automatic 512×512 JPEG compression (≤ 150 KB).
  - Updated Firebase Storage rules to support authenticated profile picture uploads.
- **Encoder & Manager Web Access**:
  - Enabled `encoder` and `manager` roles to sign in to the Web app and route directly to their respective portals (`EncoderTabsScreen` / `ManagerTabsScreen`).
- **Bug Fixes & Security Hardening**:
  - Fixed persistent rejected logout notification dialog by permitting safe resolution-field clearing in Firestore rules.
  - Fixed Firestore permission-denied errors during salesman login and superuser collection queries.
  - Fixed CTA button `TextStyle` interpolation crash on the Calls page.
- **Release Packaging**: Split Android release builds by ABI (`armeabi-v7a`, `arm64-v8a`, `x86_64`) for significantly smaller APK downloads.

### v2.3.0 — November 24, 2026

- Migrated Firebase Storage to the US bucket and updated Android package ID to `com.agile.app.jao`.
- Added Database management screen, Encoder role & portal, Salesman Classification (`Booking` / `Van Ex-Truck`), and weekly Calls Grid with Excel export.
- Hardened Firestore and Storage security rules.

### v2.1.0 — May 14, 2026

- Added company-aware branding on startup:
  - splash logo and title now sourced from `company_ID` (`logo`, `tagline`)
  - auth loading curtain logo now follows company branding
- Added company-based grouping behavior:
  - superuser/supervisor sales visibility scoped by `company_ID`
  - superuser-created users inherit creator `company_ID`
- Added `company_ID` Firestore rules and deployment guidance in docs.

### v2.0.1 — May 5, 2026

- **Feeds page** added for all three roles (salesman, supervisor, superuser).
  - Real-time timeline of active and ongoing announcements.
  - Facebook-style centered cards on web (32% width, clamped 420–620 px).
  - Salesman: tap any card to open a focused dim-overlay view.
  - Heart (like) button backed by Firestore; salesman can like but not unlike.
- **Announcements page** added for supervisor and superuser.
  - Create, edit, and delete announcements with title, message, occurrence, start/end time, and audience.
  - Optional image attachment with aggressive JPEG compression before upload (max 1280 px, quality 35).
  - Edit dialog includes inline image preview and remove-image option.
- **Navigation reordered**: Feeds tab placed after Agile in all three role tab bars and navigation rails.
- **Overflow fix**: Create Announcement form wrapped in `SingleChildScrollView` to prevent bottom overflow when an image preview is attached.
- **Security**: Firestore rules updated for `announcements`, `likes`, and `notifications` sub-collections; deployed to production.

---

## Branding

- App name: Sales Agile Monitoring
- Launcher icon source: `assets/images/JoshiAO.jpg`
