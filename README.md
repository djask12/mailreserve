# MailReserve

**Back up your Gmail and Yahoo mail to plain `.eml` files on your Mac: searchable, browsable,
and yours forever.**

[![CI](https://github.com/djask12/mailreserve/actions/workflows/ci.yml/badge.svg?branch=develop)](https://github.com/djask12/mailreserve/actions/workflows/ci.yml)
![Status: pre-alpha](https://img.shields.io/badge/status-pre--alpha-orange)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-blue)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

MailReserve is a free, open source macOS app that backs up your mailboxes over IMAP into ordinary
`.eml` files you own. Think MailStore Home, but native to the Mac.

> **Status: pre-alpha.** The backup engine, the `mailreserve` command-line tool and the menu bar app
> (settings, scheduled backups, a summary of what's backed up, and browsing and searching your mail) work
> today. See the [Roadmap](#roadmap) for what's next.

---

## What it does

- **Never lose an email.** A complete, verifiable local copy of every account: every folder and
  Gmail label, with attachments intact.
- **Open format.** One `.eml` file per message in a readable folder tree. Apple Mail, Thunderbird
  and Outlook can open them without MailReserve.
- **Set and forget.** Incremental backups on a schedule (daily or every N hours) from the menu
  bar, with clear logs of every run.
- **Fast search** across all your accounts from one window. Double-click a message to
  open it in Mail and reply or forward.
- **Safe by design.** Messages deleted on the server are kept in your archive. Backups never
  change your read/unread flags.

### What it isn't

- Not an email client: it doesn't compose or send mail.
- No cloud backup targets, restore or migration in v1 (they're on the [roadmap](#roadmap)).
- macOS only.

## How your mail is stored

Pick any destination: your internal disk, an external drive, or a mounted NAS share.

```text
MailReserve/
  mailreserve-archive.json          ← identifies this archive
  you@gmail.com/
    All Mail/2026/10/2026-10-22_Your-receipt_a1b2c3d4.eml
  you@yahoo.com/
    INBOX/2026/10/...
    2025 Mail/Q1/2025/02/...
  logs/2026-12-01_220000.log        ← what each backup did
```

- **Gmail** is saved once from *All Mail*, the folder that holds every message exactly once. A
  message's labels (Inbox, Receipts, ...) are recorded in the search index rather than copied into
  several folders. Each backup also picks up labels you've changed since the last one, asking Gmail
  only for messages that changed.
- **Yahoo and other providers** are saved as a mirror of your folder tree. Spam and Trash are
  skipped unless you ask for them.
- Every file is named `<date>_<subject>_<id>.eml`, with the date the server received it.
- The `.eml` files are the source of truth. The search index lives on your Mac, in
  `~/Library/Application Support/MailReserve`, never on the backup drive, because databases aren't
  safe on network shares. It can always be rebuilt from the files, which you can also browse or copy
  in Finder.

## Requirements

- macOS 14 Sonoma or later
- Xcode 16 or later, to build from source (free from the Mac App Store)
- A Gmail, Yahoo or other IMAP account, with an **app password** (below)

## 1. Create an app password

MailReserve signs in with an *app password*: a separate password just for this app, which you can
revoke at any time without changing your main password. It is stored only in your Mac's Keychain.

### Gmail

1. Turn on **2-Step Verification** for your Google account (required for app passwords):
   [myaccount.google.com/security](https://myaccount.google.com/security).
2. Go to [myaccount.google.com/apppasswords](https://myaccount.google.com/apppasswords), enter a
   name such as `MailReserve`, and click **Create**.
3. Copy the 16-character password. You'll paste it into MailReserve once.

Server settings (filled in automatically): `imap.gmail.com`, port `993`, SSL/TLS.

> Work or school (Google Workspace) accounts may have app passwords disabled by an admin.

### Yahoo Mail

1. Open [Yahoo Account Security](https://login.yahoo.com/account/security).
2. Click **Generate app password** (or **Manage app passwords**), name it `MailReserve`, and click
   **Generate**.
3. Copy the password.

Server settings (filled in automatically): `export.imap.mail.yahoo.com`, port `993`, SSL/TLS. This
is Yahoo's [server for downloading mail](https://help.yahoo.com/kb/SLN28681.html). The regular
`imap.mail.yahoo.com` shows only the newest 10,000 messages in each folder.

> Yahoo says folders with about 100,000 or more messages may not download fully. If a folder is
> that big, split it into smaller folders in Yahoo Mail (for example one per year), then run
> `mailreserve survey` to check the counts.

### Other IMAP providers

Use your provider's IMAP host and port (usually `993` with SSL/TLS) and an app password if your
provider offers them. Outlook.com / Microsoft 365 require OAuth sign-in, which isn't supported yet.

## 2. Install (build from source)

MailReserve isn't distributed as a signed download yet, so you build it yourself. It takes a few
minutes.

Get the code and build the command-line tool:

```bash
git clone https://github.com/djask12/mailreserve.git
cd mailreserve
swift build -c release
```

Optionally put it on your PATH (otherwise run it as `.build/release/mailreserve`):

```bash
sudo cp .build/release/mailreserve /usr/local/bin/
mailreserve --help
```

The command blocks in this README have no `#` comments, so you can paste them straight into the
Terminal (zsh treats `#` as an argument, not a comment, when you paste).

**The app**: open `App/MailReserve.xcodeproj` in Xcode, choose the **MailReserve**
scheme and **My Mac**, then press **Run** (⌘R). MailReserve appears as an icon in the menu bar (there is
no Dock icon until you open its window). Its menu shows the last backup and when the next one is due, and has
**Open MailReserve**, **Back Up Now**, **Stop Backup**, **Settings…** and **Quit**. The app and the command-line tool share the same settings
and saved passwords, so an account added with one shows up in the other.

For scheduled backups, keep the app in your **Applications** folder and run it from there: use
**Product → Archive → Distribute App → Copy App**, then move the exported MailReserve into
Applications. Open at Login (in Settings → Schedule) registers the copy that is running, so a copy
in Xcode's build folder can disappear on the next clean build.

**Notifications:** if a scheduled backup can't run (for example, the NAS share isn't connected) and
still can't an hour later, or a scheduled backup fails (say, a password was rejected), MailReserve
posts a notification, at most once per scheduled backup. When you switch on automatic backups, macOS
asks whether MailReserve may send notifications: click **Allow**, otherwise a missed backup only shows
as a ⚠ in the menu bar. Backups you start with **Back Up Now** never send one.

**First launch of an unsigned app:** if macOS says the app "cannot be opened", open
**System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only do this
once.

**Let the app read your saved passwords.** The password was saved by `mailreserve account add` (or
by the app), and the Keychain only hands it to programs on the item's access list. Clicking
**Always Allow** when macOS asks is not always enough (the app can keep asking, and a scheduled
backup at 02:00 can't click anything), so add the app by hand once:

1. Open **Keychain Access** and search for `com.mailreserve.account`.
2. Double-click the item for your address, open **Access Control**, click **+**, choose
   `/Applications/MailReserve.app`, then **Save Changes** (macOS asks for your Mac password).
3. In MailReserve, choose **Back Up Now**: no Keychain question should appear.

**Sign with your own Apple ID so rebuilds keep that access.** By default the app is signed "to run
locally" (ad hoc), which needs no Apple account, but then every rebuilt app counts as a new program
and you repeat the steps above after each update. With a free Apple ID:

1. In Xcode, **Settings → Accounts**, add your Apple ID, select it, click **Manage Certificates…**,
   then **+ → Apple Development**.
2. Check that macOS accepts it:

   ```bash
   security find-identity -v -p codesigning
   ```

   It should list `Apple Development: <your name>` and say `1 valid identities found`. If it says
   `0 valid identities found`, your Mac is missing Apple's current intermediate certificate: download
   [AppleWWDRCAG3.cer](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer) from Apple's
   [certificate page](https://www.apple.com/certificateauthority/), double-click it to add it to your
   login keychain, and check again.
3. Create `App/Config/Signing.local.xcconfig` (it is never committed) with your team ID, the 10
   characters in brackets after your name in Xcode's Accounts pane:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   CODE_SIGN_STYLE = Manual
   CODE_SIGN_IDENTITY = Apple Development
   ```

4. Build and install the app again, and add it to the Keychain item once more (steps above). From
   then on, rebuilt copies keep access.

## 3. Your first backup

With the command-line tool:

1. Choose where backups go: any folder, an external drive, or a NAS share. Mount a NAS share first
   (Finder → Go → Connect to Server, e.g. `smb://192.168.0.10/Share`); it then appears under
   `/Volumes/<share name>`. Use one of:

   ```bash
   mailreserve destination set ~/MailReserve
   ```

   ```bash
   mailreserve destination set /Volumes/Share/MailReserve
   ```

2. Add your accounts. You're asked for the app password (typing is hidden); it's tested, then saved
   in the Keychain:

   ```bash
   mailreserve account add gmail you@gmail.com
   mailreserve account add yahoo you@yahoo.com
   ```

3. Optional: see which folders are backed up, and skip some:

   ```bash
   mailreserve folders you@yahoo.com
   mailreserve folders you@yahoo.com --exclude "Unroll.me"
   ```

4. Back up, then see what happened. The first run downloads everything and can take hours (longer
   for a large Yahoo mailbox: Yahoo ends each connection after about an hour, and MailReserve
   reconnects and carries on by itself). Run it again any time: it only fetches new mail and
   continues where an interrupted run stopped.

   ```bash
   mailreserve backup
   mailreserve runs
   ```

With the app:

1. Click the MailReserve icon in the menu bar and choose **Settings…**.
2. **Accounts → Add Account…**: enter your address and app password. Gmail and Yahoo are recognised
   from the address; for anything else choose **Other (IMAP)** and enter the server. Click
   **Test Connection**, then **Add**. The password is saved in your Keychain.
3. **Backup Folder → Choose Folder…**: a folder on this Mac, an external drive or a NAS. For a NAS,
   connect to the share first (Finder → Go → Connect to Server). If the share later comes back under a
   different name, MailReserve finds the folder again and uses it.
4. **Folders**: untick anything you don't want backed up. Spam and Trash are skipped. (Gmail has
   nothing to choose: it is backed up from All Mail.) The list is fetched from the server once per
   account while MailReserve runs; click **Reload** to see folders created since.
5. Choose **Back Up Now** in the menu. The first backup downloads everything and can take a while for
   a large mailbox. Later backups only fetch new mail. **Settings… → History** lists past backups.

### Browsing your mail (app)

Choose **Open MailReserve** in the menu. The window shows your accounts with their folders and Gmail labels,
the emails in the one you pick (newest first), and the email you select. The Dock icon is there only while
the window is open; closing the window doesn't stop backups.

- Double-click an email, or click **Open in Mail**, to reply or forward. Mail gets a temporary copy, so
  nothing can change the file in your backup.
- Mail that was deleted on the server has a small box icon, and is as readable as the rest.
- **Emails can't phone home.** Scripts never run and nothing is loaded from the internet, so senders can't
  tell that you opened their email. Links open in your browser when you click them.
- **Remote images are blocked** until you click **Load Images** above the email. Loading them tells the sender
  that you opened it, when, and from which internet address. It's for that email only and is forgotten when
  you open another one. Only images are loaded, over an encrypted connection and without cookies. Ones that
  are no longer online stay blank.
- **Attachments** are listed above the email. **Open** uses a temporary copy, so save the file first if you
  want to change it. Only documents, pictures, sound and video can be opened. Everything else, such as programs,
  scripts, web pages and zip files, can only be saved. Every copy is marked as downloaded, so macOS does its usual
  safety checks.

### What's backed up (app)

**Settings… → Summary** shows how many emails are backed up and how much space they take, in total and
per account, with emails per year and the free space on the backup drive.

- Open an account to see its folders. Each one says whether it has as many emails as the server showed
  at the last backup; hover over it for both counts. *Not checked yet* means the next backup fills it
  in; click the **ⓘ** beside it for details.
- The account's own result covers the folders that are still on the server and that you back up.
  *Matches the server* means all of that mail is saved here. Your backup can hold more than the server,
  because it also keeps mail you've deleted there.
- An email in two folders counts once in the account's total, so folders can add up to more.
- If a folder holds several copies of the same email, its count includes the copies, as the server's
  does, but only one is saved. Once that mail is deleted on the server, each email counts once, so the
  number can drop a little. No email is lost.
- **Deleted on the server, kept here** counts emails that disappeared from the server after they were
  backed up.
- A folder you delete or rename on the server stays in the list with its emails, marked *No longer on
  the server*. That's also true if you empty the folder first and delete it later. To shorten the list,
  untick **Show folders no longer on the server**; their emails stay in the backup and in the totals.

### Deleting old mail to free up storage

MailReserve never deletes an email it has saved, so you can delete old mail from your provider and keep
it in your backup. Do it in this order:

1. Choose **Back Up Now**, then check in **Settings… → Summary** that the folders you want to delete say
   *Matches the server*.
2. Copy the whole backup folder to a second place, such as an external drive. Once the mail is gone from
   the server, your backup is the only copy, and MailReserve can't put mail back on a server yet.
3. Delete one small folder first and back up again. The folder should still be in the Summary tab with
   its emails (see above for why the number can drop a little).
4. Delete the rest, back up once more, and empty the provider's Trash last. Trash usually counts toward
   your storage, but emptying it can't be undone. MailReserve skips Spam and Trash by
   default.

In Gmail, delete the emails themselves: deleting a label leaves its mail in All Mail.

### Scheduled backups (app)

**Settings… → Schedule**: switch on **Back up automatically** and choose **Daily** around an hour
(say 02:00) or **Every few hours**. Then switch on **Open MailReserve at login**, so backups keep
running after a restart. macOS may ask you to allow it: open **System Settings → General → Login
Items** (the Schedule tab has a button) and switch MailReserve on.

- MailReserve must be running (it lives in the menu bar). It checks every 15 minutes and shortly
  after the Mac wakes. If the Mac was asleep or off at backup time, the backup runs soon after it
  wakes. While a backup runs, the Mac doesn't go to sleep on its own (the display still can).
- If the backup folder isn't available (a drive or NAS share that isn't connected), the backup is
  skipped and tried again every 15 minutes until it's back. MailReserve never mounts shares itself.
  The menu shows the skip, and **Settings… → History** lists it under Scheduler activity, once a
  night.
- A failed backup (no network, a password the server rejects) is tried again an hour later.
- Before relying on the schedule, run **Back Up Now** once and accept any macOS prompts (Keychain
  access, access to a network volume). Scheduled backups never show a Keychain prompt: if macOS
  hasn't been told to allow access, the backup reports it instead of waiting for a click at 2 a.m.
- The scheduler's log is `~/Library/Application Support/MailReserve/activity.log`.

## Command line

| Command | What it does |
|---|---|
| `mailreserve destination set <folder>` | Choose the backup folder (created if its parent exists). A NAS share must be mounted. |
| `mailreserve destination show` | Show the backup folder and whether it's available. |
| `mailreserve account add gmail\|yahoo\|imap <email>` | Add an account (`--host`/`--port` for other IMAP servers). |
| `mailreserve account list` / `remove <email>` | List or remove accounts. Removing keeps mail already backed up. |
| `mailreserve folders <email>` | Show which folders are backed up; `--exclude`, `--include`, `--reset` change it. |
| `mailreserve backup [--account <email>]` | Back up now: everything, or the accounts named. |
| `mailreserve search <words>` | Find emails. Narrow it with `--from`, `--to`, `--subject`, `--after`, `--before`, `--account`, `--folder`, `--has-attachment`. |
| `mailreserve index` | Prepare emails for searching that aren't ready yet (see [Searching](#searching)). |
| `mailreserve reindex [--all]` | Rebuild the search index from the files; `--all` rebuilds the main index too (see [A new Mac or a damaged index](#a-new-mac-or-a-damaged-index)). |
| `mailreserve runs [--errors]` | Recent backups, with any errors. |
| `mailreserve survey <email>` | Count the messages the server shows in each folder (downloads nothing). |

Every command has `--help`. *(Coming later: `verify` to compare the archive with the server.)*

### Searching

In the app, type in the box above the list of emails (Command-F). Results appear as you type, newest first or
best match first.

- The search covers the account, folder or label you picked on the left. While you search, it shows as a small
  *In: …* button; click that to search everything.
- The button beside the box has more filters: sender, dates and "has attachment". Each one that's on is shown
  under the box; click it to remove it.
- If your mail is still being prepared, the bottom of the list says how much can be searched so far.

In Terminal:

```bash
mailreserve search invoice '"order number"' --from delta --after 2025-03-01
```

All the words must appear somewhere in the email: subject, sender, recipients, text or attachment
names (but not what's inside the attachments). Capital letters and accents don't matter, and words in
quotes must appear together.

- Before an email can be found, MailReserve has to read it once. The app does this in the background,
  newest mail first, and the menu shows "Preparing search" while it does. New mail is added after each
  backup.
- For an archive that already exists, the first time can take a while: about two hours for 336,000
  emails on a NAS. You can quit at any time; it carries on from there. It pauses during backups.
- The search index stays on your Mac. Expect very roughly 2 GB for 300,000 emails.

### A new Mac or a damaged index

The index lives on your Mac, not in the backup folder, so a new Mac starts without one. To make it again
from your `.eml` files, which are only read, never changed:

1. Choose the same backup folder and add your accounts, as for a [first backup](#3-your-first-backup),
   but don't start a backup yet. With the app, leave automatic backups off for now.
2. Rebuild the index. If you stop it, running it again continues from there:

   ```bash
   mailreserve reindex --all
   ```

3. Back up. This fills in what the files don't contain: folders, Gmail labels, exact times and which
   emails were deleted on the server. Mail that's already in the backup isn't downloaded again (except
   the rare email that has no ID of its own; it's still saved only once).

- It reads every email, and then once more to prepare search, so on a NAS allow a few hours for a big
  archive. You can start the backup as soon as it says "The new index has … emails".
- If there's an old index that can still be read, everything the files don't contain is copied from it,
  including the list of past backups. The old index is kept beside the new one as `index.previous.sqlite`.
- Without an old index, emails already deleted on the server lose what only the index knew: their Gmail
  labels and the time of day they arrived. If you've deleted mail from Gmail to free up space, copy
  `~/Library/Application Support/MailReserve` to your new Mac first.
- If only search is wrong, `mailreserve reindex` without `--all` is enough.

## Privacy and security

- Your mail goes straight from your provider to your disk. Nothing passes through any other server.
- App passwords are stored only in the macOS Keychain.
- No telemetry, no analytics, no accounts.

## Roadmap

| Milestone | What you get |
|---|---|
| **M0** IMAP spike *(done)* | Prove the IMAP library against real Gmail and Yahoo accounts |
| **M1** Backup engine *(done)* | Full and incremental backups, Gmail label dedupe, resume after interruption, run logs, CLI |
| **M2** App shell *(done)* | Menu bar app, settings, scheduled backups, missed-backup notifications, backup summary |
| **M3** Browse and search *(done)* | Folder browser, message preview, attachments, full-text search in under a second, open in Mail |
| **M4** v0.1 release | Verify against the server, friendly error messages, tagged release |

After v0.1: restore to the original or another account, date-range backups, export
to `.mbox`, event-based triggers, SFTP/S3 destinations, encryption, searching inside attachments, OAuth, and
more.

## Contributing

Contributions are welcome. Branching, testing and CI rules live in [AGENTS.md](AGENTS.md); they apply
to people and AI coding agents alike. In short:

- Branch from `develop` (`feature/<name>`) and open a pull request back into `develop`.
- Every change ships with tests (unit, plus integration tests for anything that talks IMAP or
  writes files). CI must be green before merging.

Running the tests locally:

- `swift test` runs the unit and CLI tests.
- `scripts/test-integration.sh` runs the integration tests against a local GreenMail server (needs
  Docker).
- A nightly workflow backs up 100,000 messages from GreenMail and checks memory stays flat. To run
  a smaller version locally: `MAILRESERVE_SCALE_MESSAGES=10000 scripts/test-integration.sh Scale`.

## License

[MIT](LICENSE)

## Acknowledgements

Built with [swift-nio-imap](https://github.com/apple/swift-nio-imap),
[GRDB.swift](https://github.com/groue/GRDB.swift) and
[GreenMail](https://greenmail-mail-test.github.io/greenmail/) (for testing).
