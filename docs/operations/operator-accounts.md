# Operator accounts

An operator is a user with `super_admin` set. Operators run the installation from `/admin`:
every company, project, session and customer account, and signing in as any customer. They belong to no company,
and no company's sign-in rules apply to them
([AD-19](../planning-artifacts/architecture/architecture-federated-identity-2026-09-17/ARCHITECTURE-SPINE.md)).

## Signing in

An operator signs in at `/admin/login` with an address, a password and a 6-digit code from an
authenticator app. `/login` does not know operator accounts: their address and password are
refused there as an address that does not exist. Google, Microsoft, company SSO, passkeys and
emailed links never sign an operator in, and `/admin` refuses a session that has not proved the
code. A wrong code gets the same answer as a wrong password.

Operators do not set up their codes themselves: the console sets them up when it adds the
operator, and again when a device is lost.

## Operators are managed from the console only

`/admin` does not show operators. **Users** lists customers only, an operator has no page there,
and the user form has no **Super admin** box, so nobody becomes an operator in `/admin` and no
operator can change, sign out, impersonate or delete another one there. An operator who could
would be able to reset another operator's password and codes and take the account over. Adding,
removing and resetting operators all take the console of the `web` container, which only someone
with access to the cluster has.

## Adding an operator

Give every person their own account. A shared account cannot be taken away from one person, and
`/admin` records actions under the account, not under whoever was at the keyboard.

Run, in a container of the `web` image:

```bash
bin/rails runner 'a = Auth::OperatorAccounts.add!(email: "ops@operator.example", name: "Their Name"); puts a.password, a.totp_uri'
```

It creates a new account (never an existing one: an operator belongs to no company and cannot
sign in at `/login`), sets up its codes, records both in the audit trail, and prints the
password and the `otpauth://` URI, which carries the key of the codes. Hand both to the person
once. They add the URI to an authenticator app (1Password, Google Authenticator, Authy and the
like: paste it, or type the key from its `secret=` parameter) and sign in at `/admin/login`.
Without `name:`, the part of the address before `@` stands in. In development, run the same
command with `docker compose exec web` in front.

## The first operator of an installation

The seeds create one operator from `SUPER_ADMIN_EMAIL` and `ADMIN_PASSWORD`, without codes. Set
them up from the console:

```bash
bin/rails runner 'puts Auth::OperatorTotp.provision!(User.find_by!(email: "admin@operator.example"))'
```

It prints the `otpauth://` URI and records the setup in the audit trail.

## Lost device

Set up new codes from the console with the same command, for the person's address, and hand
over the URI. The old codes stop working.

## What /admin records

Every change an operator makes in `/admin` — any request but a GET: a save, a delete, an
impersonation — is written to **Operator actions** in `/admin`: who, when, from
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
are) and text in the address, record or path; the list is always newest first. A company's page
links to the actions on its records (**Operator actions**).

What an operator does in the app while impersonating someone is not recorded here. The start
and end of each impersonation are, in the `audits` table and in Operator actions. Each request made
while impersonating carries `impersonator=<operator's user id>` in its request log line, next to
`user=<the person impersonated>`: search the logs for it to see every page the operator opened and
every change they made as that person. The logs keep it as long as they keep any request line.

## Removing an operator

```bash
bin/rails runner 'Auth::OperatorAccounts.remove!(email: "ops@operator.example")'
```

It takes the operator access away, suspends the account, ends every session it has and records
the removal in the audit trail. The account stays, so **Operator actions** keeps naming who did
what; once removed it is an ordinary suspended account and shows in **Users**.

Keep the list of people who hold operator access outside this repository. The repository is
public.
