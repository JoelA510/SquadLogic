# SquadLogic for Windows privacy policy

Effective December 12, 2026 · Applies to the local Windows app, including optional organization connections.

**You can manage a league without a web account.** Create a local profile, leave
**Organization connections** unused and store your files outside shared or cloud-synced
folders. In this mode SquadLogic keeps league records on your PC. The maintainer has no
remote access to a local league through the app.

SquadLogic is a tool for adult league administrators. Players and families do not need
accounts. Only enter information you are authorized to use. Tell participants how your
league uses their information and obtain the permissions needed before sharing it.

## Information the app uses

- **Profile and access.** The app uses a profile name, identifier, lock settings and
  protected key material to open the right workspace. Profile names appear before unlock.
  Choose a label that reveals no sensitive information.
- **Players.** To review registrations, make teams and track eligibility, the app can keep
  names, registration identifiers, age, grade, gender, status, team and division,
  experience, evaluations, placement preferences, age exceptions, buddy requests and
  coaching responses. The registration importer uses birthdates to calculate age and
  excludes the birthdate from the saved player record.
- **Coaches.** Names, email addresses, availability, certifications, team assignments
  and links to players help the league staff teams and plan schedules.
- **League operations.** Seasons, locations, schedules, scores, facility permits,
  administrative actions, identifiers and change history support planning, accountability
  and recovery. Documents, notes and exported reports can contain personal information.

The app reads the files you choose. The [registration import rules](architecture/gotsport-import-contract.md)
limit which fields it retains. Keep guardian contacts, medical information, identity
documents and payment details out of notes and attachments. SquadLogic does not use
league records for advertising or sell them.

## Local storage and sharing

If you use both the direct installer and a packaged version on one Windows
account, they may show the same local profiles. Installing another version
does not create a privacy boundary or a backup. Close one version before
opening the other. Export and verify an encrypted league file before switching
versions or uninstalling.

The app encrypts the local league database. Windows protects its key for your Windows
account. A profile PIN or password adds another check. Without a profile lock, anyone
using your signed-in Windows account may be able to open that profile. Use separate
Windows accounts, set a strong profile password and lock the profile when you leave.

The app encrypts exported `.squadlogic` league files with a separate passphrase. Anyone
with the file and passphrase can open a copy. Source spreadsheets, ordinary exports and
copies saved by other programs do not inherit the database encryption. People with access
to those files, synced folders, printers or backups may see the contents. Choose recipients
carefully and share backup passphrases separately.

## When information leaves the PC

- **Connecting is optional.** Choosing an official or self-hosted deployment contacts that
  service and opens browser sign-in. The service processes account information, session
  credentials, organization membership and network details such as your IP address.
  Remembering sign-in lets the app reuse a protected session for that profile.
- **Review can involve a transfer.** Check the destination before starting. Previewing an
  outgoing change sends proposed records to that organization for comparison. Canceling
  the review cannot recall information already sent for preview. Confirming applies the
  reviewed changes. Transfers can include roster, schedule and facility information and
  selected permit files. Incoming transfers create or update a local copy.
- **Who receives it.** Authorized organization members and the operators of the selected
  service and its infrastructure can process shared information. The official service
  uses [Supabase](https://supabase.com/privacy) for authentication, data and file storage
  and [Vercel](https://vercel.com/legal/privacy-policy) for web hosting. Browser sign-in
  may involve [Cloudflare](https://www.cloudflare.com/privacypolicy/) for abuse prevention.
  A self-hosted operator chooses its own providers. Ask that operator about its policies.
- **Platform services.** The local Windows build disables SquadLogic's Sentry reporting.
  Windows, the Store and the WebView2 runtime may independently check for updates,
  configuration or diagnostics under your [Microsoft settings and privacy terms](https://privacy.microsoft.com/privacystatement).
  Following links or downloading from [GitHub](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)
  gives that service normal web request information.

## Access, retention and removal

Local records persist across sessions. Review, correct or export them from the unlocked
workspace. Earlier values can remain in history or backups. In **Organization connections**,
choose **Work offline** to disconnect and **Forget sign-in** to remove remembered access.
These actions leave existing league records in place.

Before removing local data, make and verify an encrypted backup if you need to keep it.
For the direct Windows installer, select **Delete app data** during uninstall to remove
app-managed profiles for that Windows account. This affects all those profiles. Manage
originals, exports, backups and other copies separately. Removing local data cannot delete
shared records. Each league or hosting operator controls its own retention, permissions,
audit history and backups.

Players, parents, coaches and administrators seeking access, correction, deletion or a
change in sharing should contact the league holding the records. Contact the selected
deployment's administrator about online copies. For general product questions, contact
the [maintainer](https://github.com/JoelA510) through the [project](https://github.com/JoelA510/SquadLogic/issues).
Use only a general question in public. Never post personal records, credentials or league
files. Report a suspected security problem [privately](../SECURITY.md).

We will update this page and its effective date when these practices change.

[Windows guide](windows.md) · [Code signing policy](code-signing.md)
