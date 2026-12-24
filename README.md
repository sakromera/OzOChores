# OzOChores

OzOChores is a native iPhone app for tracking family chores and weekly rewards using **Apple iCloud (CloudKit)**. No external servers or third-party accounts are required.

The family admin sets a price for each chore and invites family members using Apple iCloud sharing. Members record a completion date and before/after photos. Approved submissions count toward the member’s weekly earnings. The app tracks whether a closed week has been paid; it never moves money.

## Using OzOChores on family iPhones

1. Make sure each iPhone is signed in to **iCloud** (Settings → Apple Account → iCloud) and has **OzOChores** installed.
2. On the family admin’s iPhone, open **OzOChores**, tap **Start a new family**, and enter the names, currency, and time zone.
3. On **Home**, tap **Get my chore list** to answer three questions and get suggested chores with rewards, or add your own in the **Chores** tab.
4. Tap **Invite Member** on **Home** to add family members using any of three methods:
   - **Nearby:** On the member’s iPhone, open OzOChores and tap **Join my family → Join nearby**. Keep the iPhones close without touching them (touching starts iOS’s own AirDrop gesture, which apps can’t block). The admin taps **Let in** to send the invite.
   - **Invite link:** Tap **Send invite link** to send it with Messages or AirDrop.
   - **QR code:** On the other iPhone, tap **Join my family → Scan their QR code**, or use the Camera app.
5. Use **Manage iCloud sharing** anytime to view who joined, send private per-person invitations, or remove a member’s access. Note that serverless iCloud zone sharing gives accepted iCloud participants access to the shared household zone, while admin/member roles and per-member views are enforced inside the app.

## Two-iPhone release acceptance checklist

Before distributing to the whole family, verify on two physical iPhones signed in to separate Apple Accounts:
- Admin creates household, adds chores (with instructions, optional assignee, and daily limit), and invites the member via **Invite Member** (nearby, link, or QR) or **Manage iCloud sharing** (private contact invite).
- Member joins, captures a Before photo, closes and reopens the app to confirm draft persistence, adds an After photo, and submits.
- Admin inspects Before/After photos full screen with pinch-to-zoom, tests Reject with a note, approves a resubmission, and verifies the **Completed** and **Rewards** tabs.
- Verify offline cold launch displays cached household data and reconnects silently when Wi-Fi returns.
- Verify member **Leave household** and admin **Clear saved proof photos** on a paid week.

## Local development & testing

Requirements: Xcode with an iOS simulator and XcodeGen.

```sh
xcodegen generate
open OzOChores.xcodeproj
```

- Run the **OzOChores** scheme on a physical iPhone (signed with team `9Q6Y4549ZF` and CloudKit container `iCloud.com.sakromera.ozochores`).
- Run the **OzOChores** test action to execute unit tests (`HouseholdTests`).
- Run the **OzOChoresLocal** scheme on the iOS Simulator (launches with `--local` in-memory storage, no iCloud login required) or run its test action to execute `FamilyFlowTests`.

## Reward and privacy rules

- **Strict admin vs. member roles:** The family admin creates and manages the chore catalog (including the Chore Marketplace), reviews submissions in **Review**, and tracks member rewards, deductions, payouts, and all family activity in **Rewards**. Admins cannot submit chores or earn rewards. Only invited family members can select chores from the catalog and submit completions.
- **Required before and after photos:** Members must attach two different photos (Before and After) before they can submit a completed chore. Photos are resized and re-encoded on the phone before upload and stored privately in the household’s iCloud zone. There are no public photo links.
- **House rules:** Admins can change these in **Settings → House rules**; they sync to the whole family: photos per side, the photo time-gap warning (3 hours by default; it never blocks submitting), how late a chore can be submitted, whether rejecting needs a comment, when a large reward needs confirming, and the day reward weeks start.
- Weeks begin on Sunday in the household’s chosen time zone unless an admin picks another day. A new start day only affects future days, so the week before it lasts 4 to 10 days and past or paid weeks never change. Pending rewards are shown separately from earned rewards. Changes to the catalog do not change past submission prices.
- The **Rewards** tab shows each member’s current week earned and pending amounts with a progress bar, plus accumulated totals: owed but not yet paid, paid to date, and total earned. Admins switch between invited family members.
- Members can correct a pending completion date or send a new submission for a rejected chore. Completions cannot predate household creation or be in the future. An admin can reverse approval before payout.
- **Chore setup:** Admins pick their kids’ age groups, what’s in the home, and an optional weekly budget per child. The app suggests chores that fit, with up to ten ticked to start. They can add their own chores to the list too, and everything chosen is added together. The budget sets what small, medium, and large chores pay (it covers about five small and two medium chores a week) and isn’t a limit. Ages only shape the suggestions: any member can submit any chore. Running it again from the Marketplace never changes chores that are already there.
- **Mid-week payments:** Admins can pay all or part of what a member has earned so far with **Pay … now** in **Rewards**. The week stays open, later chores still count, and only what’s left is due when it ends. Swipe left on a recorded payment to undo it. If a later deduction leaves less earned than was already paid, the member owes the difference. A week that ends with nothing left to pay can be closed with **Close week**.
- **Misbehavior reports:** A member can report another member from **Home** with a category, an estimated amount, and an optional note, voice note (up to a minute), and photo. Admins are notified and either approve it with a final amount or reject it. The reported member sees the report right away, including the proof. Approved money moves from one member to the other in the week of the decision, and **Undo transfer** reverses both sides.
- **Bonus or deduction:** Admins add bonuses and take money away in one form, opened from **Home**, **Rewards**, or **Settings → Members**. Each one says where the money comes from or goes to: the family (the default) or another member. A deduction also says what happened, and can include a note, voice note, and photo. Money between two members moves in the current week. Everything else counts in the week of its date.
- **Negative balances:** Deductions and transfers can take a member below zero. The negative balance shows on their board and is taken out of what they earn in later weeks. Unpaid rewards from earlier weeks aren’t used to cover it. Weeks that ended before December 24, 2026 still stop at zero.
- **InstaPay details** can be the link in a member’s InstaPay QR code (**Scan InstaPay QR** reads it) or their Share Link, which both open InstaPay straight on them, or a mobile number, a `name@instapay` address, or a 16-digit card number, and **Choose from Contacts** fills in a phone number (or an email for Apple Cash) without giving the app access to Contacts. Card numbers are stored in an encrypted CloudKit field, shown as the last four digits except when paying or editing, and reduced to those four digits in the offline cache.
- After resolving all pending submissions for a member’s prior week, admins can optionally configure a currency-aware payout method per member (**InstaPay**, **Telda**, **Mobile Wallet**, **Apple Cash**, **Venmo**, **Cash App**, **PayPal**, **Payment Link**, or **Cash** — members can also save their own details). Tapping **Send** launches the external payment app or Messages compose sheet (and copies the exact amount where helpful) without moving money inside OzOChores or auto-locking the week. Admins can lock the balance first with **Lock first** or mark the week paid directly, recording which payout method was used. A paid week cannot be reopened or changed.
