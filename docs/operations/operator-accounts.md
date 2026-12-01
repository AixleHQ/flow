# Operator accounts

An operator is a user with `super_admin` set. Operators run the installation from `/admin`:
every company, project, session and user, and signing in as any user. They belong to no company,
and no company's sign-in rules apply to them
([AD-19](../planning-artifacts/architecture/architecture-federated-identity-2026-09-17/ARCHITECTURE-SPINE.md)).

## Signing in

An operator signs in at `/admin/login` with an address, a password and a 6-digit code from an
authenticator app. `/login` does not know operator accounts: their address and password are
refused there as an address that does not exist. Google, Microsoft, company SSO, passkeys and
emailed links never sign an operator in, and `/admin` refuses a session that has not proved the
code. A wrong code gets the same answer as a wrong password.

Operators do not set up their codes themselves. Another operator sets them up, or the console
does it for the first operator.

## Adding an operator

Give every person their own account. A shared account cannot be taken away from one person, and
`/admin` records actions under the account, not under whoever was at the keyboard.

1. In `/admin` → **Users**, create the user (or open an existing one), tick **Super admin** and
   give them a password.
2. On their page, under **Authentication codes**, click **Set up authentication codes**. The next
   page shows a QR code and the key once. Hand them to the person, who scans the QR code with an
   authenticator app (1Password, Google Authenticator, Authy and the like).
3. They sign in at `/admin/login`.

Leaving the page hides the codes for good. If the person did not get them, set them up again.
Each setup is recorded in the audit trail.

## The first operator of an installation

The seeds create one operator from `SUPER_ADMIN_EMAIL` and `ADMIN_PASSWORD`, without codes, and
nobody can set them up in `/admin` yet. Set them up from the console, in a container of the
`web` image:

```bash
bin/rails runner 'puts Auth::OperatorTotp.provision!(User.find_by!(email: "admin@operator.example"))'
```

It prints the `otpauth://` URI, which carries the key, and records the setup in the audit trail.
Add it to the authenticator app: paste the URI, or type the key from its `secret=` parameter.
In development, run the same command with `docker compose exec web` in front and the
`SUPER_ADMIN_EMAIL` address.

## Lost device

Another operator clicks **Replace authentication codes** on the person's page in `/admin` and
hands over the new ones. The old codes stop working. With no other operator left, set them up
from the console as for the first operator.

## What /admin records

Every change an operator makes in `/admin` — any request but a GET: a save, a delete, an
impersonation, codes set up — is written to **Operator actions** in `/admin`: who, when, from
which address, the record and the company it belongs to, the fields the change touched with
their old and new values, and the response status. Sign-ins at `/admin/login` are there too, and
a refused one is kept under the address that was typed. Passwords, codes, tokens, `encrypted_*`
columns and other values the app's `filter_parameters` names are masked.

Pages only looked at are recorded only where they show a customer's data: terminal sessions,
session logs (opening one and downloading it), tool results, config items, agent and OAuth
credentials, assets and their versions, task and workflow run assets, and tool files. A
controller opts in with `self.reads_recorded = true`. Other pages (projects, workflows, boards,
users and the rest) are not recorded when only opened. The files on those pages — session logs,
tool output, asset versions, task and workflow run assets, tool files — link to the page's
`download` address, not to storage: opening one is recorded as a download naming the file, and
the storage link it then hands out lasts five minutes. A controller for stored files includes
`Admin::FileDownloads`, which records its reads too.

Rows are never changed or deleted by the app and are kept with no end date. The form above the
list filters by operator (or **Refused sign-ins**), company, days (UTC, as the times in the list
are) and text in the address, record or path; the list is always newest first. An operator's page
links to their actions (**Show their actions**), and a company's page to the actions on its
records (**Operator actions**).

What an operator does in the app while impersonating someone is not recorded here. The start
and end of each impersonation are, in the `audits` table and in Operator actions. Each request made
while impersonating carries `impersonator=<operator's user id>` in its request log line, next to
`user=<the person impersonated>`: search the logs for it to see every page the operator opened and
every change they made as that person. The logs keep it as long as they keep any request line.

## Removing an operator

On the person's page in `/admin`, untick **Super admin**: `/admin` refuses them from their next
request. Or suspend the account, which ends every session it has.

Keep the list of people who hold operator access outside this repository. The repository is
public.
