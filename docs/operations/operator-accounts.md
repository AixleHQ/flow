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
nobody can set them up in `/admin` yet. Set them up from the console of the `web` container:

```bash
bin/rails admin:totp EMAIL=admin@operator.example
```

It prints the QR code and the `otpauth://` URI with the key. In development:
`docker compose exec web bin/rails admin:totp EMAIL=<SUPER_ADMIN_EMAIL>`.

## Lost device

Another operator clicks **Replace authentication codes** on the person's page in `/admin` and
hands over the new ones. The old codes stop working. With no other operator left, use
`bin/rails admin:totp` as for the first operator.

## Removing an operator

On the person's page in `/admin`, untick **Super admin**: `/admin` refuses them from their next
request. Or suspend the account, which ends every session it has.

Keep the list of people who hold operator access outside this repository. The repository is
public.
