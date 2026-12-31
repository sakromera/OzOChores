# OzOChores

OzOChores is a native iPhone app for tracking family chores and weekly rewards using **Apple iCloud (CloudKit)**. No external servers or third-party accounts are required.

Parents set what each chore pays and invite the family with Apple iCloud sharing. Kids do chores and send a before and an after photo. Approved chores count toward what the child earned that week. The app tracks whether a week has been paid; it never moves money.

Parents have three tabs: **Home** (what’s waiting, and what they owe), **Chores**, and **Pay**. Kids have two: **Chores** and **My money**. The code calls parents admins and kids members.

## Using OzOChores on family iPhones

1. Make sure each iPhone is signed in to **iCloud** (Settings → Apple Account → iCloud) and has **OzOChores** installed.
2. On a parent’s iPhone, open **OzOChores**, tap **Start a new family**, and enter the names, currency, and time zone.
3. On **Home**, tap **Get my chore list** to answer three questions and get suggested chores with rewards, or tap **+** in **Chores** to write your own or pick from the chore ideas.
4. On **Home**, tap **+ → Invite someone** to add the rest of the family in any of three ways:
   - **Nearby:** On the other iPhone, open OzOChores and tap **Join my family → Join nearby**. Keep the iPhones close without touching them (touching starts iOS’s own AirDrop gesture, which apps can’t block). The parent taps **Let in** to send the invite.
   - **Invite link:** Tap **Send invite link** to send it with Messages or AirDrop.
   - **QR code:** On the other iPhone, tap **Join my family → Scan their QR code**, or use the Camera app.
5. Everyone joins as a child. To make someone a parent, open **Settings**, tap their name, then **Make … a parent**.
6. Use **Settings → iCloud → Manage iCloud sharing** anytime to see who joined, send private per-person invitations, or take away someone’s access. Note that serverless iCloud zone sharing gives accepted iCloud participants access to the shared household zone, while admin/member roles and per-member views are enforced inside the app.

## Two-iPhone release acceptance checklist

Before distributing to the whole family, verify on two physical iPhones signed in to separate Apple Accounts:
- A parent starts the family, adds chores (with instructions and a daily limit), and invites the child with **Invite someone** (nearby, link, or QR) or **Manage iCloud sharing** (private contact invite).
- The child joins, takes the before photo, closes and reopens the app to check that the chore is under **Finish these**, adds the after photo, and sends it.
- The parent looks at the photos full screen with pinch-to-zoom, sends the chore back with a note, approves it from **Home** once it’s sent again, and checks the amounts in **Pay** and in the child’s **My money**.
- Tapping a notification opens the right page on both iPhones, with the app open and closed.
- Verify offline cold launch displays cached household data and reconnects silently when Wi-Fi returns.
- Verify **Leave family** on the child’s iPhone and **Clear saved photos** on a paid week.

## Local development & testing

Requirements: Xcode, and XcodeGen to create the project. Only the **OzOChoresLocal** scheme needs a simulator.

```sh
xcodegen generate
open OzOChores.xcodeproj
```

- Run the **OzOChores** scheme on a physical iPhone (signed with team `9Q6Y4549ZF` and CloudKit container `iCloud.com.sakromera.ozochores`).
- Run the **OzOChores** test action to execute unit tests (`HouseholdTests`), or run `scripts/test-fast.sh`. It runs them directly on the Mac, without a simulator, and skips them if nothing changed.
- Run the **OzOChoresLocal** scheme on the iOS Simulator (launches with `--local` in-memory storage, no iCloud login required) or run its test action to execute `FamilyFlowTests`.

## Reward and privacy rules

- **Parents and kids:** Parents add and change chores, review what’s sent, and pay. They can’t do chores or earn rewards. Only kids can do chores. Everyone who joins by invite starts as a child, and only the parent who started the family can make someone a parent.
- **Required before and after photos:** A chore needs two different photos, before and after, before it can be sent. Photos are resized and re-encoded on the phone before upload and stored privately in the household’s iCloud zone. There are no public photo links.
- **Reviewing:** Home shows waiting chores with their photos, so a parent can approve one without opening it. A chore that was finished very quickly, or sent more than once for one day, has to be opened first. A chore that’s sent back can be sent again. An approval can be undone until the week is locked or paid.
- **House rules:** Parents can change these in **Settings → House rules**; they sync to the whole family: photos per side, the photo time-gap warning (3 hours by default; it never blocks sending), how late a chore can be sent, whether sending back needs a note, how fast a finish gets flagged, when a large reward needs confirming, and the day reward weeks start.
- Weeks begin on Sunday in the household’s chosen time zone unless a parent picks another day. A new start day only affects future days, so the week before it lasts 4 to 10 days and past or paid weeks never change. Chores can’t be from before the family was set up or in the future. Changing a chore doesn’t change what it paid before.
- **Pay** shows every child at once, with past weeks that are still due first. **My money** shows a child what’s still to be paid, week by week, and what they’ve earned and been paid in total.
- **Chore setup:** Parents pick their kids’ age groups, what’s in the home, and an optional weekly budget per child. The app suggests chores that fit, with up to ten ticked to start. They can add their own chores to the list too, and everything chosen is added together. The budget sets what small, medium, and large chores pay (it covers about five small and two medium chores a week) and isn’t a limit. Ages only shape the suggestions: any child can do any chore. Running it again from **+** in **Chores** never changes chores that are already there.
- **Mid-week payments:** Parents can pay all or part of what a child has earned so far with **Pay early** in **Pay**. The week stays open, later chores still count, and only what’s left is due when it ends. Swipe left on a recorded payment to undo it. If a later deduction leaves less earned than was already paid, the child owes the difference. A week that ends with nothing left to pay can be closed with **Close week**.
- **Reports:** A child can tell a parent about another child from the bottom of **Chores**, with a category, an estimated amount, and an optional note, voice note (up to a minute), and photo. Parents are notified and either approve it with a final amount or decline it. The reported child sees the report right away, including the proof. Approved money moves from one child to the other in the week of the decision, and **Undo transfer** reverses both sides.
- **Bonus or deduction:** Parents add bonuses and take money away in one form, opened from **+** on **Home** or from the child’s page. Each one says where the money comes from or goes to: the family (the default) or another child. A deduction also says what happened, and can include a note, voice note, and photo. Money between two children moves in the current week. Everything else counts in the week of its date.
- **Negative balances:** Deductions and transfers can take a child below zero. The negative balance shows on their pages and is taken out of what they earn in later weeks. Unpaid rewards from earlier weeks aren’t used to cover it. Weeks that ended before December 24, 2026 still stop at zero.
- **InstaPay details** can be the link in a child’s InstaPay QR code (**Scan InstaPay QR** reads it) or their Share Link, which both open InstaPay straight on them, or a mobile number, a `name@instapay` address, or a 16-digit card number, and **Choose from Contacts** fills in a phone number (or an email for Apple Cash) without giving the app access to Contacts. Card numbers are stored in an encrypted CloudKit field, shown as the last four digits except when paying or editing, and reduced to those four digits in the offline cache.
- **Paying:** Once every chore of a past week is reviewed, a parent can pay it. Each child can have their own way to get paid (**InstaPay**, **Telda**, **Mobile Wallet**, **Apple Cash**, **Venmo**, **Cash App**, **PayPal**, **Payment Link**, or **Cash**), which they or a parent can set. The first step opens the payment app or Messages and copies the exact amount where that helps. It never moves money inside OzOChores. The second step is **Mark week as paid**, which records how it was paid. **Lock the week first** keeps the amount from changing in between. A paid week can’t be reopened or changed.
