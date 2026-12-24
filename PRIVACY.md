# Privacy Policy — OzOChores

**Effective Date:** December 24, 2026  
**Developer:** Sakr Omera

**OzOChores** is a family chore and weekly reward tracker for iPhone and iPad. OzOChores does not collect, sell, share, or track personal data.

## 1. Data We Collect
None. OzOChores operates with no developer servers, no advertising SDKs, and no third-party analytics or crash telemetry.

## 2. Apple iCloud (CloudKit) Storage
All household data—including household name, member display names, optional payout details (such as a payment link, username, phone number, email, or card number), chore definitions, Before & After proof photos, misbehavior reports (including any note, voice recording, or photo attached to them), reward balances, deductions, and payout records—is stored exclusively in your private and shared **Apple iCloud (CloudKit)** container and cached locally on your device for offline access. This data is governed by Apple’s Privacy Policy and is never accessible to the developer. OzOChores never processes financial transactions; when an admin opens an external payment app (such as InstaPay, Telda, Apple Cash via Messages, Venmo, Cash App, or PayPal), the transfer happens directly in that app.

If you save a card number so an admin can pay it through InstaPay, only the number is stored, never the expiry date or security code. It is encrypted on your device before it is sent to iCloud, can be read only by your household, and only its last four digits are kept in the offline copy on your devices.

## 3. Permissions Used
- **Camera:** Used to capture Before and After photos of completed chores and optional photos for misbehavior reports, and to read a QR code when you scan a family invite or tap **Scan InstaPay QR**. Scanning happens on your device and doesn’t take or save a photo. Capture timestamps are read locally on-device to validate completion timing, and other photo metadata is stripped before upload to iCloud.
- **Microphone:** Used only while you record a voice note for a misbehavior report. The recording is stored in your household’s iCloud. In the app, only admins and the two members involved can play it.
- **Local Network:** Used optionally when someone joins a household nearby, to find the admin’s iPhone and send the iCloud household invite directly between the two devices.
- **Contacts (no permission needed):** If you tap **Choose from Contacts** to fill in payout details, Apple’s contact picker gives OzOChores only the name and the phone number or email you pick. The app cannot see the rest of your contacts.
- **Notifications:** Used to deliver Apple Push Notifications for chore submissions, approvals, rejections, misbehavior reports, deductions, and weekly payouts.

## 4. On-Device Preferences
OzOChores saves your selected color theme and appearance mode locally on your device using Apple’s standard `UserDefaults`.

If you use the optional chore setup, your answers (your children’s age groups, what’s in your home, and a weekly budget) are saved only on your device. They aren’t sent to iCloud, shared with your household, or included in device backups, and they are deleted when you leave or delete the household. The chores you choose to add are stored in your household’s iCloud like any other chore.

## 5. Deleting Your Data
- **Household Owners** can permanently delete the entire household—including all chores, photos, submissions, and reward history in iCloud—from **Settings → Household Access → Delete household**.
- **Members & Co-Admins** can leave a household anytime from **Settings → Household Access → Leave household**.
- **Admins** can purge proof photos from paid weeks anytime inside **Rewards** while keeping reward totals intact.

## 6. Children’s Privacy
OzOChores is intended to be set up and managed by parents or household admins using Apple iCloud family sharing. No data is transmitted to the developer or any third party.

## 7. Contact
Updates to this policy are posted at https://github.com/sakromera/OzOChores/blob/main/PRIVACY.md.  
For privacy questions or support, email saker.omera@gmail.com or open an issue at https://github.com/sakromera/OzOChores/issues.
