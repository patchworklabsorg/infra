# ad

The `patchwork.internal` directory, built around the Patchwork business units. The names here match Google Workspace, Google Cloud and Mercury, so a person or a dollar is in the same business unit in each system.

| File | Contents |
|---|---|
| `org.json` | The source of truth: OUs, people, their org attributes, role groups, resource groups. |
| `converge.ps1` | Makes AD match `org.json`. Idempotent, supports `-WhatIf`, logs every change. |
| `TIERING.md` | Proposal: the tier model, the Tier 0 authentication policy silo, just-in-time Domain Admin, break-glass and LAPS. |
| `../tests/ad/` | A test that runs `converge.ps1` against an in-memory directory. `nix flake check` runs it. |

## Model

- **Attributes carry the org chart.** `company` = `Patchwork Labs inc.`, `division` = business unit, `department` = sub-department, plus `title` and `manager`. Board members and officers have no manager.
- **OUs are for policy and delegation only.** They match the Workspace OUs.
- **AGDLP.** People go in global role groups (`roleGroups`, `Groups/Roles`, for example `board`, `infra`). Role groups go in domain local access groups (`resourceGroups` and `hostGroups`, `Groups/Resources`, for example `password-reset`, `lnx-warp-admins`). Only access groups get permissions. The board and the officers are groups, never OUs.
- **Group names.** A managed group has a plain name: lower case words joined by hyphens, with no `GG-` or `DL-` prefix. The scope (global or domain local) shows the kind, not the name. The `lnx-<host>-users` and `lnx-<host>-admins` host groups keep their names. See "Group names" below.
- **Exception: `vpn-users`.** This domain local group in `Groups/Resources` holds people directly, because no role group fits yet (`"allowUserMembers": true`). The NPS policy on shuttle for the IKEv2 VPN checks it. Only person accounts can be members: `nix flake check` refuses an admin account, because Protected Users cannot use MS-CHAPv2.
- **Tier 0.** `adm_mayonej` (in `Admin-Accounts`) is the only person with Domain Admins, through `tier0-admins`. Daily accounts get no admin rights. `svc-ansible` stays in Domain Admins, because Ansible manages the DCs.
- **Break-glass.** The built-in `Administrator` (RID 500) is disabled, because `builtinAdministrator.enabled` is `false`. The script finds it by SID, so a rename does not hide it. It disables the account only while an admin account in `org.json` is enabled and is in Domain Admins (direct or nested). Otherwise it reports this and keeps the account enabled. It removes the account from the groups in `builtinAdministrator.removeFrom` (Enterprise Admins, Schema Admins). Nobody knows its password: `ansible-playbook ad.yml -t administrator-random` sets a discarded random one. Any Domain Admin path can reset it and enable the account. DSRM on each DC (LAPS-DSRM) is the last resort. `ansible-playbook ad.yml -t breakglass-alert` writes an event (source `Patchwork-Alert`) to the Application log of each DC when the account is used. Mail is off by default. To read the events, see "Alerts" in [`../ansible/README.md`](../ansible/README.md). See [`TIERING.md`](TIERING.md) section 4.
- **Login names.** `sam` is the sAMAccountName, the internal username. It does not change. People log in with their UPN, `<upn>@patchworklabs.org`. `upn` is the part before the @. If you leave it out, it is the same as `sam`. The rule for a person is the last name and the first initial (`mayonej`), the same in AD and in Microsoft 365.
- **Email addresses.** The UPN is also the primary email address. `aliases` lists the other addresses of a person. The script writes them to `mail` and `proxyAddresses`, and Microsoft Entra Cloud Sync sends them to Microsoft 365. See "Email addresses" below. The script adds the UPN suffix to the forest. Admin accounts keep `<sam>@patchwork.internal`.
- **Match on both.** The script finds each user by `sam` first, then by UPN. If the two find different accounts, it reports this and changes nothing for that user. It never makes a second account for a person who already has one.
- **Community members belong to Weave.** Weave creates them in `Users/Members` with `svc-weave-ldap`. `converge.ps1` never changes anything in that OU, or the members of `ganymede-users`.
- **AD holds the only password.** Weave checks a password with an LDAPS bind as the person, and writes a new password to AD with `svc-weave-ldap`. See "Weave" below.
- **The Weave link is `employeeID`.** It holds the Weave public id (`PWL...`, the OIDC `sub`). `weaveId` in `org.json` sets it for staff. Weave sets it for the members that it creates.

```mermaid
flowchart LR
  user["sidwaa"] --> role["ganymede-admins (global)"]
  infra["mayonej (mayonej@patchworklabs.org)"] --> infragrp["infra (global)"]
  infragrp --> lnx["lnx-warp-admins (domain local)"]
  lnx --> perm["sudo on warp"]
  adm["adm_mayonej"] --> t0["tier0-admins"] --> da["Domain Admins"]
```

These accounts existed before `org.json`. They keep their sAMAccountNames:

| `sam` | UPN | Kind |
|---|---|---|
| `mayonej` | `mayonej@patchworklabs.org` | Daily account of Jasper Mayone |
| `adm_mayonej` | `adm_mayonej@patchwork.internal` | Tier 0 account of Jasper Mayone |
| `klukask` | `klukask@patchworklabs.org` | Kieran Klukas |
| `petrarcad` | `petrarcad@patchworklabs.org` | Dominic Petrarca |
| `svc-ansible`, `svc-lnx-join`, `svc-dhcp-dns`, `svc-pve-ldap` | not managed | Service accounts. The script does not create them. |
| `svc-weave-ldap` | none | Weave service account. The script creates it disabled. See "Weave". |

| OU | Holds |
|---|---|
| `Users/Staff`, `Users/Board-Only` | Staff, and directors with no operational role |
| `Users/Sponsored-Projects/<project>` | Organizers of a fiscally sponsored project |
| `Users/Members` | Community members (Weave) |
| `Users/Test` | Temporary test accounts. See "Test accounts". |
| `Service-Accounts`, `Disabled` | Non-human accounts, suspended accounts |
| `Admin-Accounts/Tier0`, `Tier1`, `Tier2` | Admin accounts by tier. `adm_mayonej` and `svc-ansible` are in `Tier0`. `Tier1` and `Tier2` are empty. |
| `Groups/Roles`, `Groups/Resources` | Global role groups, domain local resource groups |
| `Computers`, `Servers` | Workstations; member servers and lab hosts |
| `Servers/Tier0` | Tier 0 member servers: bobbin, shuttle and spool. No Tier 1 rights. |

## Run it

Run on a DC, or on a host with RSAT, as `adm_mayonej`. The GPO step needs the GroupPolicy module (GPMC).

```powershell
.\converge.ps1 -WhatIf            # read the WOULD lines
.\converge.ps1                    # Build
```

From the control node, Ansible can run Build on loom as `svc-ansible` (`../ansible/README.md`, tag `converge`):

```sh
cd ansible
ansible-playbook ad.yml -t converge                              # -WhatIf
ansible-playbook ad.yml -t converge -e ad_converge_apply=true    # Build
```

Logs go to `C:\ProgramData\Patchwork\ad-converge\`. Each run ends with a count of changes, reports and errors. A REPORT line needs a person to look at it. The script changes nothing for it.

New accounts are disabled and must change the password at the next logon. The script never sets, reads or logs a password. To start an account, set a first password (or let Weave set it), then enable the account.

## Where the accounts go

```mermaid
flowchart LR
  org["ad/org.json"] -- "converge.ps1" --> ad["AD (patchwork.internal)"]
  ad -- "Entra Cloud Sync, with password hashes" --> entra["Microsoft Entra"]
  entra --> m365["Microsoft 365 mail"]
  entra -- "provisioning and SAML sign-in" --> google["Google Workspace: Docs and Drive"]
  ad -- "LDAPS" --> weave["Weave (production)"]
```

The Cloud Sync agent runs on loom. Its scope is `Users/Staff` and `Users/Board-Only` only. Attributes sync about every 20 minutes, and passwords in 2 to 5 minutes. A password with "must change at next logon" does not sync. HackBoston, hackathon.help, admin accounts, service accounts and members do not sync to Entra. Do not add `adm_mayonej` to the scope.

## Move from the old tree

The old tree is `OU=Patchwork-Objects`. Do these steps in order, with `-WhatIf` first each time.

1. `.\converge.ps1` (Build). This makes the new tree. It moves nothing.
2. Run Build again. It removes the daily accounts from the admin groups only when each admin account is enabled and had a Domain Admins path before the run started. The run that adds the `tier0-admins` path never removes the old path. Direct memberships of admin accounts (for example `adm_mayonej` in Domain Admins) are only reported. They stay until JIT works and `tiering.jit.removeStanding` is `true` (see "Tier 0").
3. Point the join rights at the new computer OUs. In `ansible/inventory/group_vars/patchwork.yml`, set `ad_computer_ou_server` to `OU=Servers,OU=Patchwork,DC=patchwork,DC=internal` and `ad_computer_ou_client` to `OU=Computers,OU=Patchwork,DC=patchwork,DC=internal`. Run `ansible-playbook ad.yml -t join-delegation`.
4. Set `computerOU` in `modules/ad-join` to the new `Servers` OU.
5. `.\converge.ps1 -Phase Migrate`. It copies the GPO links to the new OUs, moves every object, and changes the `lnx-*` and app groups to domain local. It reports each object that it cannot place. Add each one to `org.json` and run Migrate again.
6. Check: SSH to a lab host as an AD user, sudo, VPN login through shuttle, GPOs on bobbin and shuttle (`gpresult /r`).
7. `.\converge.ps1 -Phase Prune`. It deletes the old OUs. It refuses while any object is still in them.

## Usernames

Each person gets a username made of the last name and the first letter of the first name, in lower case. If the name is taken, add a number, from 1 up: the first free one. Jasper Mayone is `mayonej`. If Jade Mayone joins later, Jade is `mayonej1`, and the next one is `mayonej2`.

- No check enforces this rule. The person who adds the account must follow it, and so must Weave when it creates members.
- The username is the sAMAccountName and also the part of the UPN before the @.
- The rule is the same for staff, directors and the members that Weave creates. Only the login domain is different: staff and directors log in as `<username>@patchworklabs.org`, members as `<username>@members.patchworklabs.org`. So a member login never looks like a staff address and never matches a mail alias or a Workspace group. The `@members` address has no mailbox.
- One username belongs to one person in all domains. `mayonej1` is never a member and a different staff person.
- A name is taken when any user, group or computer in the domain has it as sAMAccountName, in any OU, also `Disabled`. It is also taken when an account has it as a UPN name or an address (`mail`, `proxyAddresses`), when a Workspace group has it as an address, or when `org.json` uses it.
- Do not give the username of a former person to another person. Old files, logs and mail belong to that name.
- A username does not change when a person with the same name leaves, or when a member becomes staff. In that case only the login domain changes. First check that the username is not a mail alias or a Workspace group address on `patchworklabs.org`. If it is, the person gets the next free name. This is the only case in which a username changes.
- Use only `a-z` and `0-9`. Write other letters in `a-z` first (`Muñoz` is `munoz`), then leave out spaces, hyphens and apostrophes. A person with one name gets that name, with no first letter. If nothing is left, an admin chooses the name.
- Use 16 characters at most, with the number. AD permits 20 in a sAMAccountName, and `adm_` needs four. Shorten the last name, and keep the first letter and the number.
- Admin accounts are `adm_<username>`, service accounts are `svc-<name>` and test accounts are `test-<purpose>`.
- Accounts that are older than this rule keep their names (`cj`, `daniel`, `logan`, `wei`).

## Add a person

Add an entry to `users` in `org.json`, and add the person to their role groups:

```json
{ "sam": "examples", "kind": "person", "ou": "Users/Staff",
  "givenName": "Sam", "surname": "Example",
  "division": "Programs", "department": "Project Ganymede",
  "title": "Volunteer", "manager": "sidwaa", "weaveId": "PWL5A1B2C3D4" }
```

This person logs in as `examples@patchworklabs.org`. See "Usernames" for the name. Leave out `upn`, because it is the same as `sam`. For a person who gets Microsoft 365 mail, add `aliases` (see "Email addresses"). Before you add a person, look for an account that they already have. If one exists, use its sAMAccountName as `sam`. Also look in AD for the new name, because Weave can have given it to a member. Do the same check for each new `upn` and alias: Build does not see that a member has the same username, because the domain is different.

For the Patchwork email signature, add a person with a mailbox to the group that has the Outlook add-in. See [`docs/outlook-addin.md`](https://github.com/patchworklabsorg/patchworklabs.org/blob/main/docs/outlook-addin.md) in the website repo.

`weaveId` is the public id of the person in Weave (the `PWL...` id on the Weave admin page). It is the OIDC `sub`. Build writes it to `employeeID`. Copy the id from Weave. Do not make one up. If the person has no Weave account yet, leave out `weaveId`. Build then reports `<sam> has no weaveId` on each run. `nix flake check` refuses an id that is not `PWL`, one digit and nine upper-case hex digits, and the same id on two people.

Ask a new staff or board person to add an authenticator app in Weave (`/profile/two_factor`). It is not required for the staff role. Without it, anybody who can open their mailbox can reset the AD password in Weave, and with it the Microsoft 365 password.

Add the person to `all-staff`, so `PSO-Staff` applies. `nix flake check` fails for an account that no PSO applies to. `division` and `department` must be a pair from `divisions`. `manager` is a `sam`, or `null` for no manager. Group members are `sam` values. A key you leave out is not managed. A key set to `null` clears the attribute. To suspend a person, set `"kind": "disabled"` and `"ou": "Disabled"`, and take them out of every group. Build disables the account, but does not move it to `Disabled`: it only reports the place. Move it by hand. For a person in `Users/Staff` or `Users/Board-Only`, the move deletes the mailbox, so do the steps in "Remove a person". Build does not manage `aliases` for a disabled account: the addresses stay in AD until a person removes them.

For a person in `Users/Staff` or `Users/Board-Only`, continue with these steps:

1. Make sure that the entry has `givenName` and `surname`. Google refuses a user without a first and a last name, and Build does not check this.
2. Merge the change, then run Build (see "Run it").
3. Set a first password and enable the account. "Must change at next logon" stops the password sync, so clear it, or have the person change the password first.
4. Wait for Cloud Sync, or use "Provision on demand" in the Entra admin center with the DN of the person. Check the UPN and the addresses in Entra.
5. Give the person a Microsoft 365 license. This makes the mailbox.
6. Assign the person to the Google app in Entra (Enterprise applications, "Google Cloud / G Suite Connector by Microsoft"). Entra then creates the Google user in `/Staff`. Move a board member to `/Board-Only` by hand.
7. Add the person to their Google groups by hand. Group provisioning is off.
8. Add the person to `$SharedMailboxes` and `$Lists` in `../exchange/setup-shared-addresses.ps1`, if they need a shared address. Then run the script again with `-CatchAll -Apply`. Without this, the catch-all rule takes the mail for the new address. See [`../exchange/README.md`](../exchange/README.md).

A person of a sponsored project gets a Google account by hand, and signs in directly to Google. Do not do steps 4 to 8 for them.

## Remove a person

These steps are for a person in `Users/Staff` or `Users/Board-Only`. Do them in order.

1. On loom, run `Disable-ADAccount <sam>`. In the Entra admin center, block the sign-in of the person and revoke their sessions. The mailbox stays. If the person has an admin account (`adm_<sam>`), disable it too. Remove their staff role in Weave: a passkey or an email link signs in to Weave without the AD password.
2. Remove the assignment of the person to the Google app in Entra. Entra then suspends the Google user, and does not delete the user or the Drive files. Check in the Google Admin console that the user is suspended. Do this before step 6: if the person is still assigned when Entra deletes the account for good, Entra can also delete the Google user and the Drive files.
3. Save the mail that Patchwork must keep.
4. In `../exchange/setup-shared-addresses.ps1`, remove the person from `$SharedMailboxes` and `$Lists`: `Members`, `Posters` and `InboxCopy`. Give a list that is then empty a new member. Run the script with `-Apply`. It never removes access: it names what is left in its `REPORT` lines. Remove that access in Exchange, and run the script again until no line names the person. Do this before step 6, while Exchange still shows the person by address.
5. In `org.json`, set `"kind": "disabled"` and `"ou": "Disabled"`, and remove the person from every group. Merge the change, then run Build.
6. Build does not move the account. On loom, run `Get-ADUser <sam> | Move-ADObject -TargetPath 'OU=Disabled,OU=Patchwork,DC=patchwork,DC=internal'`. `Disabled` is not in the scope of Cloud Sync, so the next sync deletes the Entra user and the mailbox (soft delete, 30 days).
7. After the sync, run the Exchange script with `-CatchAll -Apply`.
8. Remove the person from the Google groups by hand.

## Email addresses

Patchwork moved its `patchworklabs.org` mail from Google Workspace to Microsoft 365 on 2026-12-23. Microsoft Entra Cloud Sync reads the login from `userPrincipalName`, and the addresses from `mail` and `proxyAddresses`. So AD must hold the final values before a person syncs for the first time.

The MX record points to Microsoft 365. In Exchange, `patchworklabs.org` is an "Internal relay" domain. Keep it that way while the catch-all rule is in use: an authoritative domain refuses mail to an unknown address before the rule sees it. The shared addresses (`receipts@`, `security@` and others) are in Exchange. See [`../exchange/README.md`](../exchange/README.md).

The primary address of a person in Google is the same as the UPN. Entra matches a Google user on it, so do not rename one of them alone.

| `sam` | UPN, login and primary address | Aliases |
|---|---|---|
| `mayonej` | `mayonej@patchworklabs.org` | `jasper`, `jasper.mayone`, `jsp` |
| `klukask` | `klukask@patchworklabs.org` | `kieran`, `kieran.klukas`, `krn`, `kieran.kluklas` |
| `petrarcad` | `petrarcad@patchworklabs.org` | `dominic`, `dominic.petrarca`, `dom` |
| `sidwaa` | `sidwaa@patchworklabs.org` | `adam.sidwa` |

`kieran.kluklas` has a spelling error. It is an address in Google, so it stays: each address that worked in Google must continue to work.

Add `aliases` to a person in `org.json`. Each alias is the part before the @, in lower case:

```json
{ "sam": "mayonej", "kind": "person", "aliases": ["jasper", "jasper.mayone", "jsp"] }
```

For a person with `aliases`, Build sets:

- `mail` to the UPN.
- `proxyAddresses` to `SMTP:<UPN>` and one `smtp:<alias>@patchworklabs.org` for each alias. `SMTP:` in capitals is the primary address. `smtp:` in lower case is an alias. There is one `SMTP:` value.

Rules:

- `"aliases": []` gives the person the primary address only. A person without the key keeps the `mail` and `proxyAddresses` that AD has. The script does not read or change them. To stop the management of a person, remove the key. The values stay in AD.
- Build compares `proxyAddresses` as a set. A different order is not a change. A different case is a change.
- Build removes an SMTP address that is not in `org.json`. The change line shows it: `Set ... (proxyAddresses loses smtp:old@patchworklabs.org)`. Read these in the `-WhatIf` run. It keeps a value of another type, for example `x500:` or `sip:`.
- An address must belong to one account. Build reports an address that another user in `org.json` has, or that another object in AD holds (as its UPN, its `mail` or a value of its `proxyAddresses`). It then changes no attribute of that person, and does not create the account: the UPN is the primary address, so it must not move without the other addresses. Group membership still converges.
- To move an alias from one person to another, run Build two times. The first run takes the alias from the first person and reports the second person. The second run gives it to the second person. To swap aliases between two people, remove both aliases in the first run and add them in the second.
- `aliases` is only for a person with a `patchworklabs.org` UPN. HackBoston and hackathon.help keep their mail and their sign-in on Google, and must not sync to Entra. Service accounts and admin accounts get no address. `aliases` on a disabled account has no effect.
- `nix flake check` refuses an alias that is not a lower case local part, `aliases` together with `mail`, `aliases` on an account of another domain, an address on two users, and an address that is also a Workspace group address in `terraform/workspace/main.tf` or a shared mailbox, list or alias in `exchange/setup-shared-addresses.ps1`.

The old login of a person stays as an alias, so mail to it arrives. It is not a login after the change. The sAMAccountName of `mayonej`, `klukask` and `petrarcad` does not change: SSH to a lab host (`ssh mayonej@weft`), `sudo` and `PATCHWORK\mayonej` work as before. The VPN and each other login that uses the UPN need the new UPN.

### Rename of adam.sidwa to sidwaa

The account of Adam Sidwa gets a new sAMAccountName, `sidwaa`, so that it follows the same rule as the others. `converge.ps1` finds a user by `sam`, and it does not rename a user. Rename the account by hand, on loom as `adm_mayonej`, before the first Build with this `org.json`:

```powershell
Set-ADUser adam.sidwa -SamAccountName sidwaa
```

The object, its SID, its DN (`CN=Adam Sidwa`), its password, its SSH keys and its group memberships stay. Weave finds the account by `employeeID`, so Weave sign-in does not change.

If Build runs before the rename, it makes no second account: it reports that `adam.sidwa` holds the address `adam.sidwa@patchworklabs.org`. But it removes `adam.sidwa` from `ganymede-admins`, `weft-admins` and `all-staff`, because that name is not a member in `org.json`. He then cannot log in to weft, and `PSO-Staff` does not apply to him. Rename the account and run Build again to put the memberships back.

On weft, the login name becomes `sidwaa` (`ssh sidwaa@weft`). The uid and the groups come from the SID, so they do not change. The home directory comes from the name (`fallback_homedir = /home/%u`), so it changes from `/home/adam.sidwa` to `/home/sidwaa`. The first login as `sidwaa` makes a new, empty `/home/sidwaa`, and the old files stay in `/home/adam.sidwa`. Move the directory before that login, as root on weft, while he is logged out:

```sh
sss_cache -E                          # forget the old name
mv /home/adam.sidwa /home/sidwaa      # same uid, so no chown
```

Paths in his own files that name `/home/adam.sidwa` (shell profiles, Docker or editor config) need a change by him, or a link: `ln -s /home/sidwaa /home/adam.sidwa`.

To go back: `Set-ADUser sidwaa -SamAccountName adam.sidwa` on loom, `mv /home/sidwaa /home/adam.sidwa` and `sss_cache -E` on weft, then revert `org.json` and run Build.

## Password policy

`passwordPolicy` in `org.json` sets the password and lockout rules. Build makes AD match it. Times are in days or minutes. A time of `0` means never. For `minPasswordAgeDays`, `0` means no minimum age, and the Build log shows it as `MinPasswordAge=never`.

| Policy | Applies to | Min length | Expires | History | Lockout |
|---|---|---|---|---|---|
| Default domain policy | Everyone else, for example Weave members | 12 | never | 24 | 10 tries, 15 min |
| `PSO-Tier0` (precedence 10) | `tier0-admins` | 20 | never | 24 | 5 tries, 30 min |
| `PSO-Service` (precedence 20) | `service-accounts` | 32 | never | 24 | none |
| `PSO-Staff` (precedence 30) | `all-staff` | 14 | never | 24 | 10 tries, 15 min |

Complexity is on for all policies. A lower precedence wins when two PSOs apply to one account. `PSO-Service` has no lockout, because a lockout would stop the service. A new rule applies at the next password change. It does not expire a password that exists.

`PSO-Staff` has a minimum password age of 0 (`minPasswordAgeDays`), so a person can replace a temporary password immediately. Build does not manage the minimum age of the other policies. A new policy gets the AD default of 1 day. A person with no minimum age can change the password 25 times in a row to use an old one again, so the history of 24 is a weaker rule for staff.

A PSO applies to global groups, not to OUs. Each role group in `appliesTo` must be in `roleGroups`. The script removes a PSO subject that is not in `org.json`. It reports a PSO in AD that is not in `org.json`, and does not delete it.

The `Default Domain Policy` GPO also holds the default domain settings. The DC applies the GPO again, and the GPO values replace the values that the script sets. Set the same values in the GPO (Computer Configuration, Policies, Windows Settings, Security Settings, Account Policies). If the GPO and `org.json` are different, each Build shows a change for the default domain policy.

## Tier 0: silo and just-in-time admin

The `tiering` block in `org.json` holds the Tier 0 authentication policy silo and the switches for just-in-time (JIT) admin. The design and the decisions are in [`TIERING.md`](TIERING.md) (PR #18). Build makes AD match the block.

| Key | Value | Effect |
|---|---|---|
| `silo` | `T0-Silo` | The authentication policy silo. |
| `enforce` | `false` | Audit mode. The DCs log what they would refuse (events 305, 306) and refuse nothing. `true` enforces the silo, `T0-User` and `T0-Computer`. |
| `userPolicy` | `T0-User` | 240-minute TGT, and a TGT only from a device in `T0-Silo`. AD makes the TGT non-renewable. |
| `computerPolicy` | `T0-Computer` | No TGT lifetime and no condition. Microsoft says not to set a TGT lifetime for computers. |
| `servicePolicy` | `T0-Service` | 60-minute TGT, no device condition, always in audit mode. Not in the silo and not assigned. It is for `svc-ansible` in TIERING.md step 5b. |
| `users` | `adm_mayonej` | Silo members. Only admin accounts. |
| `computers` | `LOOM`, `SPINDLE`, `BOBBIN`, `SHUTTLE`, `SPOOL` | Silo members, without the `$`. A computer that does not exist yet (`SPOOL`) is reported and skipped. |
| `jit` | see below | Just-in-time admin. |

Each account gets two things: access to the silo (`Grant-ADAuthenticationPolicySiloAccess`) and the silo assigned to it (`Set-ADAccountAuthenticationPolicySilo`). Build never takes an account out of the silo. It reports an account that has access but is not in `org.json`. The built-in Administrator is never added: the KDC exempts it from every authentication policy.

```mermaid
flowchart LR
  adm["adm_mayonej"] -- member --> silo["T0-Silo"]
  dev["LOOM, SPINDLE, BOBBIN, SHUTTLE, SPOOL"] -- members --> silo
  silo -- user policy --> tu["T0-User: 240 min TGT, device in T0-Silo"]
  silo -- computer policy --> tc["T0-Computer"]
  ts["T0-Service: 60 min, not assigned"]
```

### JIT switches

| Key | Value now | Effect |
|---|---|---|
| `jit.enabled` | `false` | While `false`, Build manages the members of `tier0-admins` like every other group. When `true` and the AD Privileged Access Management feature is on, Build stops managing that group's members. A member with a time to live is a grant, and Build logs it as INFO. Build reports every standing member. When the feature is off, Build reports this and acts as if `enabled` were `false`. |
| `jit.removeStanding` | `false` | When `true` (and JIT is active), Build removes the standing admin memberships of admin accounts: the standing members of `tier0-admins`, direct members of Domain Admins and Enterprise Admins that `privileged.allowedDirectMembers` does not allow, and admin accounts in `jit.standingGroups` (`DnsAdmins`, `DHCP Administrators`). It refuses when no allowed admin account (`svc-ansible`) is an enabled direct member of Domain Admins, so a fallback path stays. Until then, each of these memberships is a REPORT line. |
| `jit.eligible` | `tier0-eligible` | Who can ask for a grant. The `PatchworkT0` endpoint allows only this group. `PSO-Tier0` applies to it too, so `adm_mayonej` keeps its password policy without standing admin. |
| `jit.defaultHours`, `jit.maxHours` | 1, 4 | The grant length. `ad.yml -t jit-endpoint` copies these to the DCs. `nix flake check` refuses a maximum over 4 hours. |

The order is in `../ansible/README.md`, "Tier 0 run order". Test a grant before you set `removeStanding`. `nix flake check` refuses `removeStanding` without `enabled`.

## Delegation

The goal: an admin cannot reset another admin. Only Domain Admins can. Domain Admins is Tier 0 only (`adm_mayonej` through `tier0-admins`, and `svc-ansible`). No ACL can stop a Domain Admin. So the protection is to keep Domain Admins small, and to give the lower tiers rights that never reach an admin or a service account.

The exception that the request named: `adm_mayonej` can reset the built-in `Administrator`. It is a Domain Admin, so it can already do that. Nothing extra is set for it. But the GPO `T0-Builtin-Administrator-Disabled` (`ansible/ad.yml -t admin-disabled-gpo`) keeps the account disabled on the DCs. To enable it for break-glass, a Domain Admin must first disable the GPO link on the domain root. Otherwise the DCs disable the account again at the next security policy refresh. See [`TIERING.md`](TIERING.md) section 4 for the steps.

The `delegation` block in `org.json` holds the rights. Build makes AD match it.

| Role group (global) | Resource group (domain local, holds the ACEs) | OU | Rights | Deny |
|---|---|---|---|---|
| `tier2-helpdesk` | `password-reset` | `Users/Staff`, `Users/Board-Only`, `Users/Sponsored-Projects` and their child OUs | On user objects: reset password, write `lockoutTime` (unlock), write `pwdLastSet` (change at next logon), read all | `Admin-Accounts` (all tiers), `Service-Accounts`, `Servers/Tier0` |
| `tier1-admins` | `password-reset` | same as above | same as above | same as above |
| `tier1-admins` | `server-computer-admin` | `Servers`, `Computers` and their child OUs | Create and delete computer objects. Full control of computer objects (reset password, DNS host name, SPN and the rest) | `Admin-Accounts` (all tiers), `Service-Accounts`, `Servers/Tier0` |
| `svc-lnx-join` (not a group) | none (`ansible/ad.yml -t join-delegation` sets its rights) | `Servers`, `Computers` | Join computers | `Servers/Tier0` |
| `svc-weave-ldap` (not a group) | none (`"principal"` in `delegation.grants`) | `Users/Staff`, `Users/Board-Only`, `Users/Sponsored-Projects` and their child OUs, and `Users/Test` | On user objects: reset password, change password, write `lockoutTime` (unlock, because a reset does not unlock), read all. No other attribute writes. | `Admin-Accounts` (all tiers), `Service-Accounts`, `Servers/Tier0`, `Disabled` |
| `svc-weave-ldap` (not a group) | none | `Users/Members` | Create user objects. On user objects: reset password, change password, write `pwdLastSet`, `lockoutTime`, `userAccountControl`, `employeeID`, `givenName`, `sn`, `displayName`, `mail`, `userPrincipalName`, read all. No delete. | same as above |

```mermaid
flowchart LR
  t2["tier2-helpdesk (global)"] --> pr["password-reset (domain local)"]
  t1["tier1-admins (global)"] --> pr
  t1 --> ca["server-computer-admin (domain local)"]
  pr -- "reset, unlock, pwdLastSet" --> people["Users/Staff, Board-Only, Sponsored-Projects"]
  ca -- "computer objects" --> srv["Servers, Computers"]
  pr -. deny .-> adm["Admin-Accounts/*, Service-Accounts, Servers/Tier0"]
  ca -. deny .-> adm
  da["Domain Admins (Tier 0 only)"] -- "everything" --> adm
```

Rules:

- **On `Users/Members`, only Weave.** Weave owns it. An OU with `"managed": false` names its `"owner"` (`svc-weave-ldap`). `nix flake check` refuses a grant to a group on that OU or on an OU above it, and a `"principal"` grant there to anybody but the owner. Nothing on `Disabled`, and nothing on the Domain Controllers OU.
- **A grant to a service account is the exception to AGDLP.** Use it only for the account of one integration, like `svc-lnx-join`. A group would let a person get the same rights by a group change. `nix flake check` refuses a `"principal"` that is not a service account in `org.json`, and refuses any grantee that has no deny on `Admin-Accounts`, `Service-Accounts` and `Servers/Tier0`.
- **No group except Domain Admins has rights on `Admin-Accounts`.** A Tier 1 admin account (in `Admin-Accounts/Tier1`) cannot reset another Tier 1 account or a Tier 0 account. `password-reset` and `server-computer-admin` also get an explicit deny there, in case somebody grants them a right on a parent OU later. The deny covers write, create, delete, permissions, owner and every extended right (reset password too). Read stays allowed.
- **Tier 0 servers are in `Servers/Tier0`.** A Tier 1 admin with full control of the bobbin computer object could take over the CA (for example with resource-based constrained delegation), and with it the forest. So the deny on `Servers/Tier0` beats the right that `Servers` gives. The same deny covers `svc-lnx-join`, whose join rights on `Servers` reached bobbin and shuttle before this change. `tiering.serverOU` names the OU. Build moves each computer in `tiering.computers` that is not a DC into it.
- **Both role groups are empty.** Add a member only after you make a Tier 1 or Tier 2 admin account in `Admin-Accounts/Tier1` or `Tier2`. Do not add a daily account.
- **Helpdesk can reset each person in the three people OUs.** That includes `mayonej`, whose `infra` membership gives sudo on the lab hosts. Keep this in mind before you add a member to `tier2-helpdesk`. An account with `adminCount=1` (it was in a protected group once) has inheritance off. No delegated right reaches it until a Domain Admin clears `adminCount` and turns inheritance on again. Build reports each such account.
- **Extra ACEs.** Build adds a missing ACE, and never removes one. It reports each explicit allow ACE that gives more than read on an OU in the block (and on the Domain Controllers OU), unless it is a default ACE (SYSTEM, Domain Admins, Enterprise Admins, Administrators, Account Operators, Print Operators) or `delegation.knownAces` lists it. `Account Operators` can create and delete accounts in every OU by default. Keep it empty. Build reports its members.
- **AdminSDHolder.** SDProp copies the ACL of `CN=AdminSDHolder` to each protected account every 60 minutes. Build only reports: an account in `delegation.expectAdminCount` without `adminCount=1`, an account with `adminCount=1` that is not in that list, and an ACE on AdminSDHolder from a principal that is not there by default.

### How Build moves the admin accounts and the Tier 0 servers

`adm_mayonej` and `svc-ansible` are in `Admin-Accounts`, and bobbin and shuttle are in `Servers`. Build moves an object only **down**, into a child OU of the OU that it is in now, inside `OU=Patchwork`. The GPOs of the old OU still apply in the child OU, and group memberships, the silo membership and `manager` follow the move. So the first Build after this change moves:

- `adm_mayonej`, `svc-ansible`: `Admin-Accounts` to `Admin-Accounts/Tier0`.
- `BOBBIN`, `SHUTTLE`: `Servers` to `Servers/Tier0`.

Each move is one `Move to ... (a child OU of its OU)` line. Any other difference (up, or to another branch) stays a REPORT for Migrate.

## Test accounts

Make each temporary account, such as the one for the Weave staging tests, in `Users/Test`. Do not use a people OU or `Users/Members`.

- An admin makes, changes and deletes these accounts by hand. They are not in `org.json` (`nix flake check` refuses them there), and Build does not touch them.
- Name the account `test-<purpose>`, and write the owner and the end date in its description.
- Use only a staging Weave id (`SPWL...`) as `employeeID`. Production Weave looks for `PWL...` ids, so it does not find the account. Never use the `PWL...` id of a person: production Weave would then link that person to the test account.
- Do not add the account to a group. It then has no access that needs a group, such as a lab host or the VPN. It is still in Domain Users.
- The default password policy applies, not `PSO-Staff`. It has a minimum password age of 1 day. Before a password change within 24 hours of the last one, set "change password at next logon", or AD refuses the change for its age. A reset without the current password does not have this limit.
- Keep this OU out of Entra Cloud Sync. The sync scope names `Users/Staff` and `Users/Board-Only`. Never set it to `Users` or to an OU above it, because that includes this OU.
- `svc-weave-ldap` has the same rights here as on the people OUs. `password-reset` has none.
- Delete the account when the test ends, and remove the link in staging Weave. Weave pins the `objectGUID`, so a new account with the same Weave id does not work until the link is removed.

## Add a sponsored project

1. Add the project to `divisions."Sponsored Projects"`.
2. Add the OU `Users/Sponsored-Projects/<project>` to `ous`.
3. Add a role group `<project>-organizers` (for example `hackboston-organizers`) with its organizers.
4. Use the same project name as in Workspace and Mercury.

## Add a program

1. Add the program to `divisions.Programs`.
2. Add `<program>-admins` and, if needed, `<program>-users` (for example `ganymede-admins`, `ganymede-users`). Set `"manageMembers": false` on a group that another system fills.
3. Program staff stay in `Users/Staff`. Their `department` is the program.

## Group names

`nix flake check` (`tests/ad-org.nix`) enforces these rules for `roleGroups` and `resourceGroups`:

- The name is lower case letters and digits, in words joined by hyphens, 64 characters or fewer. `board`, `tier0-admins` and `vpn-users` pass. `GG-Board` and `Domain-Users` fail.
- The name does not start with `lnx-`. That prefix is for the `hostGroups` templates.
- sAMAccountName is one namespace for users, groups and computers, and AD compares it without case. So a group name must not be a `sam` in `users`, a host in `linuxHosts`, `retiredHosts` or `tiering.computers`, a built-in group (`Administrators`, `Users`, `Domain Users` and the others), a reserved name, or the name of another group.
- A group name must not be the local part of a Workspace group address on another domain (`organizers@hackboston.dev`). A UPN must not be a Workspace group address. The check reads the addresses from `../terraform/workspace/main.tf`.
- `formerNames` must not hold a current group name or a `sam`, and one former name belongs to one group only.

The role groups that have a Workspace group have the same name as its address: `board` is `board@patchworklabs.org`, `infra` is `infra@patchworklabs.org`. See `../terraform/workspace/README.md`.

## Rename a group

A rename must keep the group object. The SID stays, so the members, the nesting, the ACEs, the PSO links and the silo and JIT references stay. Do not delete a group and make a new one.

1. In `org.json`, change `name`, and add the old name to `formerNames`: `{ "name": "infra", "formerNames": ["GG-Infra"], ... }`. Change every reference in the repo (members, `appliesTo`, `privileged`, `tiering.jit`, `delegation`).
2. Run `.\converge.ps1 -WhatIf`. Each rename shows as `WOULD Rename group <old> to <new> (sAMAccountName)` and `WOULD Rename group CN <old> to <new>`. A `displayName` that holds the old name shows as `WOULD Set displayName`. There must be no `Create ... group` line, no member change and no `Allow for` or `Deny for` ACE line for the renamed groups. Look for `REPORT Group <name>` lines: a conflict blocks the rename.
3. Run `.\converge.ps1`. Each line is a `CHANGE`. A second run has zero changes.
4. Refresh the systems that keep a group name (see below).
5. Keep `formerNames` until every system uses the new names. Remove it in a later change.

Build finds a group by its name, then by a former name. If it finds the group under its name AND under a former name, it cannot know which object is right. It writes `REPORT Group <name> exists more than once` and does not touch that group, its members, or any group, PSO or ACE that names it. Delete or rename the wrong object by hand, then run Build again.

### Refresh after a rename

| System | What keeps the name | What to do |
|---|---|---|
| JIT endpoint on loom and spindle | `jit.json` and the `RoleDefinitions` of `PatchworkT0.pssc` name `tiering.jit.group` and `tiering.jit.eligible` | `ansible-playbook ad.yml -t jit-endpoint`. It writes the new names and registers the endpoint again. Until then, `Request-T0Admin` looks for the old group names and fails. |
| Break-glass alert task | The event filter holds the SID of `privileged.tier0Group` | Nothing is required: the SID does not change. Run `ansible-playbook ad.yml -t breakglass-alert` only after Build. Before the rename it stops, because `privileged.tier0Group` does not exist yet. After Build a rerun changes nothing. |
| NixOS hosts (sssd) | The cache holds the nested group names (`infra` in `lnx-<host>-*`) | On each host: `sudo sss_cache -E`, or wait for the cache to expire. Login and sudo use the `lnx-` groups, which keep their names. |
| Proxmox (`pve01`) | An AD or LDAP realm with a group filter or synced groups, if one is set up by hand | Change a filter that names a `GG-` group. Then run `pveum realm sync <realm>`. This repo has no realm config. |
| NPS on shuttle | A Windows Groups condition in a network policy | NPS keeps the SID. Open `nps.msc` and check that each condition shows the new name. |
| GPO security filtering | The GPO ACL | A GPO ACL holds SIDs, so the filter stays. Check with `Get-GPPermission -All`. |
| Workspace and GCP | Group addresses | No change. The addresses already have the plain names. |

## Add a lab host

Add the host to `flake.nix`, and add its name to `linuxHosts`. `nix flake check` fails until both lists match. Build then makes `lnx-<host>-users` and `lnx-<host>-admins`, with `infra` in both.

## Give a team one lab host

To let a team log in to one host only, make a role group for that host (for example `weft-admins`) and add it to `hostGroupMembers` for that host. Membership in `admins` is root on that host, so use a group for this purpose only, not a project group. The kind is the end of the template name: `users` for `lnx-<host>-users`, `admins` for `lnx-<host>-admins`. `infra` stays in both.

```json
"hostGroupMembers": {
  "weft": { "users": ["weft-admins"], "admins": ["weft-admins"] }
}
```

- Members of `lnx-<host>-users` can log in to that host over sshd, by SSH key only. The key comes from the person's `altSecurityIdentities` (`SSHKey:<key>`, `modules/ad-join`).
- Members of `lnx-<host>-admins` get sudo with their AD password. On an app host, sudo and the docker group are root, so this gives every secret on that host.
- The account must be enabled, with a password set.
- The tailnet policy (jaspermayone/infra `tailscale/policy.hujson`) must also let the person reach the host on port 2222.
- `nix flake check` refuses a host that is not in `linuxHosts`, a kind that is not a template, a value that is not a list, duplicates, a member that is not a role group, and a privileged group (tier 0, `tier1-admins`, `tier2-helpdesk`, `password-reset`, `server-computer-admin`, `privileged.groups`). Build reports an entry that matches no host or kind.
- Apply it with Build (`.\converge.ps1 -WhatIf`, then `.\converge.ps1`, see "Run it"). `ansible/ad.yml -t host-groups` only creates the groups and sets no members. A host's sssd cache can keep the old membership: run `sudo sss_cache -E` on the host.

## Retire a lab host

Move its name from `linuxHosts` to `retiredHosts`, and remove it from `flake.nix`. Build deletes its `lnx-<host>-users` and `lnx-<host>-admins` groups. Delete its computer object in AD by hand.

## Weave

AD (`patchwork.internal`) is the password store for Weave (`weave.patchworklabs.org`). This is on in production (`AD_ENABLED` in `hosts/alastor/weave.nix`). Staging Weave has no AD. AD holds the only copy of the password of each person who is linked to an AD account. A person without an AD account keeps a Weave password.

```mermaid
sequenceDiagram
  participant P as Person
  participant W as Weave (alastor)
  participant D as loom / spindle (LDAPS 636)
  P->>W: sign in with a password
  W->>D: search employeeID = PWL... (svc-weave-ldap)
  W->>D: bind as the person, with the password
  D-->>W: success or failure
  P->>W: change password
  W->>D: write unicodePwd (svc-weave-ldap)
```

Weave is not the sign-in for Google Workspace, and it does not write Google users or groups. A person in `Users/Staff` or `Users/Board-Only` signs in to Google through Microsoft Entra:

```mermaid
sequenceDiagram
  participant P as Person
  participant G as Google Workspace
  participant E as Microsoft Entra
  P->>G: sign in with the UPN
  G->>E: SAML (SSO profile "Microsoft")
  P->>E: passkey or password
  E-->>G: SAML response, primary email = UPN
  G-->>P: signed in
```

- The SSO profile applies to the Workspace OUs `/Staff` and `/Board-Only`. The `/Sponsored-Projects` OUs sign in directly to Google. Do not change that.
- A Google super admin skips SSO and signs in directly to Google with 2-Step Verification. Use a separate admin account in the root OU for this, and keep it out of Entra provisioning. It is a Google account only, with its own password. Its address is not in this file, because this repo is public.
- Entra provisioning uses the Google authorization of one super admin. Before you remove the super admin role from that account, authorize the Google app in Entra again with another super admin. If you do not, provisioning stops.
- Entra checks a password against the hash that Cloud Sync sent. So Google and Microsoft 365 sign-in work when loom, spindle or Weave is down.

### svc-weave-ldap

| Item | Value |
|---|---|
| Account | `svc-weave-ldap` in `Service-Accounts`. Build creates it disabled, with "change password at next logon". |
| Password policy | `PSO-Service` through `service-accounts`: 32 characters, no lockout. |
| Rights | The two `svc-weave-ldap` rows in the delegation table above. |
| Denied | `Admin-Accounts` (all tiers), `Service-Accounts`, `Servers/Tier0`, `Disabled`. A deny covers write, create, delete, permissions, owner and every extended right. |
| Not delegatable | `ansible/ad.yml -t svc-posture` sets AES only and "not delegatable". `-t audit` checks it. |
| Password store | `secrets/weave-ldap.age` (agenix), password only. Recipients: `jsp` and `alastor`, the host that runs Weave. |

The deny on `Service-Accounts` covers `svc-weave-ldap` itself, but it is an inherited deny. The default ACL of a user object gives Everyone and SELF an explicit "change password" right, and an explicit allow wins over an inherited deny. So Weave can change its own password when it knows the old one. A compromised Weave can rotate the password, and then the copy in `weave-ldap.age` is stale. Watch for event 4723 on `svc-weave-ldap`.

### What Weave cannot reach

- **Admin accounts, service accounts, Tier 0 servers, disabled accounts.** No grant reaches these OUs, and an explicit deny stops a grant on a parent OU later.
- **Members of protected groups.** SDProp sets `adminCount=1` on each member of a protected group (Domain Admins and the others), turns ACL inheritance off on the account, and copies the ACL of `CN=AdminSDHolder`. The Weave ACEs on the people OUs are inherited ACEs, so they never reach such an account. That includes a daily account that was a Domain Admin once (`mayonej` today) until a Domain Admin clears `adminCount` and turns inheritance on again. Build reports each such account (see "AdminSDHolder" above). Do not add `svc-weave-ldap` to AdminSDHolder.
- **The Domain Controllers OU.** It is not in `org.json`, so no grant can name it. Build reports any extra ACE there.

Weave owns each member object that it creates. An owner can change the ACL of its object. This is limited to objects in `Users/Members`, with two guards in Build:

- **No takeover by name.** Weave picks the sAMAccountName of a member. Build never manages an account that is in `Users/Members` (or in the old `Members` OU), even when its name is a `sam` in `org.json`. It reports the account and does not add it to a group. Without this, a member named like a new admin entry would get the groups of that entry, up to Domain Admins.
- **Owner report.** Build reports each managed account whose owner is `svc-weave-ldap`.

To make a member into staff: check the username (see "Usernames"), move the account out of `Users/Members` by hand, set its owner to Domain Admins (`dsacls "<dn>" /takeownership`, as a Domain Admin), add it to `org.json` with its sAMAccountName as `sam` and with `aliases` (`[]` if there are none), then run Build. Without `aliases`, the `mail` value that Weave wrote stays, and Entra Cloud Sync can carry it to Microsoft 365.

### The link: employeeID

| Account | Who sets `employeeID` |
|---|---|
| Staff, board, organizers (`kind: person`) | Build, from `weaveId` in `org.json`. Weave has no write right on it there. |
| Members in `Users/Members` | Weave, when it creates the member. |
| Admin and service accounts | Nobody. `nix flake check` refuses `weaveId` on them. Weave must never link one. |

A key that is absent is not managed: Build does not clear an `employeeID` that is there. `"weaveId": null` clears it. If the id is the `employeeID` of another account, Build reports this and does not set it. Weave can give a user a new public id (`regenerate_p_id`). Then the link breaks. Change `weaveId` in `org.json` at the same time.

### What Weave must do

- Find the account by `employeeID`. Accept a bind only for an account in `Users/Staff`, `Users/Board-Only`, `Users/Sponsored-Projects` or `Users/Members`. Staging Weave also accepts `Users/Test`. Weave searches all of `OU=Patchwork` today and has no list of OUs.
- Limit wrong passwords per account below the AD lockout (`PSO-Staff`: 10 in 15 minutes; default policy: 10 in 15 minutes). Read `badPwdCount` before the bind and stop near the limit. Otherwise anybody on the internet can lock a person out of AD (VPN, sudo, every AD sign-in) through the Weave login page.
- Give each member a username by the rule in "Usernames". Look in the whole domain for the name as a sAMAccountName, UPN name, `mail` or `proxyAddresses`: AD itself does not refuse a name that is an alias of another person. If AD refuses the name because another account got it first, try the next number. Weave cannot see `org.json` entries that Build did not apply yet, so run Build soon after you add a person. It cannot see Workspace group addresses, but a member login cannot match one.
- Set the UPN of a member to `<username>@members.patchworklabs.org`. `upnSuffix` on `Users/Members` in `org.json` is the domain, and Build adds it to the forest. Build does not write the UPN of a member.
- Keep a suspended member in `Users/Members`. Build does not take over an account by name there, but it does in `Disabled`.
- Disable a member. Do not delete one: `svc-weave-ldap` has no delete right.
- `ganymede-users` has `"manageMembers": false`, but `svc-weave-ldap` has no right on it. An admin manages its members by hand until a later change gives Weave that right.

### LDAPS

Both DCs serve LDAPS on TCP 636. Read on 2026-10-20 with `openssl s_client`:

| DC | Certificate | Valid until |
|---|---|---|
| `loom.patchwork.internal` (10.90.3.10) | SAN `DNS:loom.patchwork.internal`. EKU server auth, client auth, smart card logon. Empty subject. | 2027-08-01 |
| `spindle.patchwork.internal` (10.90.3.11) | SAN `DNS:spindle.patchwork.internal`. Same EKU. | 2027-08-01 |

The issuer is `CN=Patchwork-Issuing-CA` (bobbin, valid until 2031-08-01). Its issuer is `CN=Patchwork-Root-CA` (pattern, offline). AD CS renews the DC certificates by autoenrollment. Weave must trust the issuing CA and the root CA, and must verify the host name:

1. Run `ansible-playbook ad.yml -t ca-check`, then `ansible-playbook ad.yml -t ca-chain`. This writes `ansible/files/pki/patchwork.internal-ca-chain.pem`. The chain is public. Commit it.
2. Give Weave that file as its LDAPS trust list, with host name checks on.
3. Connect to `loom.patchwork.internal` and `spindle.patchwork.internal` by name, not by IP address, and not by `patchwork.internal`. The certificates have no other name. Weave runs in Docker containers on alastor, and a container does not read `/etc/hosts` of the host. So map the two names to the tailnet addresses of the DCs in the Weave module (`--add-host` on the web and worker containers), not with `networking.hosts`.

Weave does this in `hosts/alastor/weave.nix`: the `ad` block gives production the env, `extraHosts` and `volumes`. Staging has no AD: `svc-weave-ldap` can reset the password of each staff person, so staging must not hold its password. To test AD on staging again, make a second account with rights on test accounts only. `tests/weave-alastor.nix` checks that the settings reach production web and worker only. If a DC joins the tailnet again, its address changes: read it with `tailscale ip -4 loom` and change `extraHosts`. Roll-out, linking and roll-back are in "Turn on AD in production Weave" below.

### Network

alastor reaches the DCs over the tailnet on TCP 636 only. The grant is in `jaspermayone/infra`, `tailscale/policy.hujson` (`tag:ingress` to `tag:patchwork-dc`, `tcp:636`). The DCs join the tailnet through `ansible/windows.yml` with that tag. Both are separate PRs. Merge the policy PR first, then the `windows.yml` PR, then run `windows.yml`. Until then, Weave cannot reach LDAPS from alastor.

### Start Weave on AD: steps for an admin

Do these by hand, in order. Use `-WhatIf` first each time.

1. `.\converge.ps1 -WhatIf`, then `.\converge.ps1` on loom as `adm_mayonej`. It creates `svc-weave-ldap` (disabled), adds it to `service-accounts`, and sets the Weave ACEs and denies.
2. Make a random password of 32 characters or more. Do not write it in a file in a repo. Do not paste it in a chat.
3. On loom, as `adm_mayonej`:

   ```powershell
   Set-ADAccountPassword -Identity svc-weave-ldap -Reset -NewPassword (Read-Host -AsSecureString 'svc-weave-ldap password')
   Set-ADUser -Identity svc-weave-ldap -ChangePasswordAtLogon $false
   Enable-ADAccount -Identity svc-weave-ldap
   ```

4. Store the password with agenix: `cd secrets && agenix -e weave-ldap.age`. Add the entry to `secrets/secrets.nix` first, with the recipients `jsp` and `alastor`. Then give it to Weave in `hosts/alastor/weave.nix`.
5. `ansible-playbook ad.yml -t svc-posture`, then `ansible-playbook ad.yml -t audit`.
6. Add the `weaveId` of each staff person to `org.json`, and run Build again.

### Turn on AD in production Weave

**The merge in this repo is the approval.** It changes nothing on alastor at that moment. But from then on, the next deploy of alastor after a `patchwork-infra` lock change in `jaspermayone/infra` turns AD on, also when somebody makes them for another reason. alastor does not upgrade itself. So finish "Before the merge" first.

**It is also the approval of the automatic links.** After the deploy, Weave links a person who is not a Weave admin, and who has an `employeeID` in AD, at their next sign-in or when they open `/password`. No command is necessary, and nothing stops it. Weave links an admin (admin, superadmin or owner) only through `active_directory:link_user`.

alastor has little free memory. Each `bin/rails` command starts one more copy of Weave (about 300 MB). Run one at a time, and wait until it ends. Do not start a second one when the first is slow.

Before the merge:

1. The staging test plan is done (weave repo, `docs/ACTIVE_DIRECTORY.md`). On 2026-12-26 steps 2, 3, 6 and 8 passed. Step 5 (expired password) is not confirmed, and steps 7, 10 and 12 did not run. The owner accepted this. Until step 5 passes, do not give anybody a password that must change at the next logon.
2. Find who Weave will link by itself. On loom: `Get-ADUser -LDAPFilter '(employeeID=*)' -Properties employeeID | Select-Object SamAccountName, Enabled, employeeID`. Look up the role of each person at `https://weave.patchworklabs.org/admin/users`. Get a yes for the links of those who are not admins. If one answer is no, do not merge.
3. Each production admin has a passkey, or an email link that works and a second factor. When AD is on and Weave cannot use it, the password sign-in of every admin stops, linked or not. Check the same for each admin on staging that a test linked to AD: their staging password no longer works.
4. Set a new `svc-weave-ldap` password, because staging has had the old one. Do steps 2 to 4 of "Start Weave on AD" above, without `Enable-ADAccount`. AD sign-in on staging stops when AD has the new password. Put the new `weave-ldap.age` in the pull request that turns AD on. If it is not there, production gets the old password. If it is on `main` before that pull request, staging gets the new one.
5. `PSO-Staff` has a minimum password age of 0 in AD: merge the change to `org.json` and run Build. Without it, a person who got a temporary password must wait a day before AD accepts their own.
6. Each person who will be linked has an authenticator app in Weave (`/profile/two_factor`). A passkey alone is enough only for an admin or a role that must have two factors: for others, an email link still signs in alone. Cloud Sync sends the AD password to Microsoft Entra, so a reset in Weave also changes the Microsoft 365 and Google password.
7. Each person can sign in to Weave without their `patchworklabs.org` mailbox: with a passkey, or with an email link to another address. They cannot open that mailbox before they have a password.

Then:

8. Check that production Weave (`/var/lib/weave/image-ref` on alastor) is commit `3fcf709` or newer. It ran that commit on 2026-12-26, after the staging tests. In the weave repo, `git merge-base --is-ancestor 3fcf709 <production commit>` must succeed. If it fails, deploy Weave to production first. Then update `patchwork-infra` in `jaspermayone/infra` and deploy alastor. `weave-web` and `weave-worker` restart, so Weave is down for about a minute.
9. On alastor: `sudo rm -r /run/weave-staging-ad`. It holds the old password. A reboot removes it too.
10. On alastor: `docker exec weave-web bin/rails active_directory:doctor`. It must show `enabled: true` and `usable: true`. This checks the settings only. It does not connect to a DC. When it ends, run the same command in `weave-staging-web`. It must show `enabled: false`. If it does not, `weave-staging-env.age` or the staging Rails credentials still turn AD on, and password sign-in on staging fails. Remove the setting there, deploy, run `sudo systemctl restart weave-staging-web`, and check again.
11. Show the AD account of one person. This changes nothing. It is also the first real test of the network, the certificate and the service account.

   ```sh
   docker exec -e P_ID=<id> weave-web bin/rails active_directory:link_user
   ```

   Compare the DN and the `objectGUID` with AD. `Get-ADUser` shows the GUID in another byte order, so print it in the order that Weave uses:

   ```powershell
   $u = Get-ADUser -LDAPFilter '(employeeID=<id>)'
   $u.DistinguishedName; -join ($u.ObjectGUID.ToByteArray() | ForEach-Object { $_.ToString('x2') })
   ```

12. Link that person: the same command with `-e CONFIRM=1`.
13. That person signs in with an email link or a passkey, opens `/password` in the next 15 minutes, and sets a password under "Forgot your password?".
14. Continue only if Weave showed "Your password was changed" in step 13. On loom, read `PasswordLastSet` and `Enabled` of the account. `PasswordLastSet` must have the time of step 13. If it has an older time, do step 13 again. If it is empty, run `Set-ADUser <sam> -ChangePasswordAtLogon $false`. If the account is disabled, run `Enable-ADAccount <sam>`. Do this before they sign in with the password: Weave shows "Invalid email or password" for a disabled account. Then they sign out, and sign in with the new password.
15. Link the other admins in the same way, one at a time. Do steps 13, 14 and 16 also for a person whom Weave links by itself.
16. Check the sync. Wait 5 minutes, then that person signs in at `https://myaccount.microsoft.com` with the new password. A password that must change at the next logon does not sync.

An account with `adminCount=1` cannot use "Forgot your password?" (see "What Weave cannot reach"). It must use the form that asks for the current password. On 2026-12-24 none of the four staff and board accounts had it.

### Change the svc-weave-ldap password when production uses AD

Password sign-in stops for each admin and each linked person from step 3 until the deploy ends. Email links and passkeys work.

1. Tell the Weave admins. Make sure that you can deploy alastor at once.
2. Make the new password and store it with agenix (steps 2 and 4 of "Start Weave on AD"). Open the pull request with the new `weave-ldap.age`, and wait until its checks pass. Do not merge it yet.
3. Set the password in AD (step 3 of "Start Weave on AD"). `Enable-ADAccount` is necessary only if the account is disabled.
4. Merge the pull request, update `patchwork-infra` in `jaspermayone/infra`, and deploy alastor. Weave reads the file at each bind, so it needs no restart.
5. Sign in to Weave with an AD password.

### Roll back AD in production Weave

If the reason is a security fault in Weave or alastor, first run `Disable-ADAccount svc-weave-ldap` on loom. Password sign-in then stops for each admin and each linked person, so use a passkey or an email link. After the roll-back it works again only for admins who are not linked (see the table below). The roll-back leaves the password on alastor. Before AD is on again, set a new one and run `Enable-ADAccount svc-weave-ldap`.

When both DCs are down, a roll-back is not necessary. Only password sign-in stops, also for admins who are not linked. Email links and passkeys work.

1. Set `AD_ENABLED` to `"false"` in `hosts/alastor/weave.nix`, and keep the rest of the block. In the same commit, change `AD_ENABLED=true` to `AD_ENABLED=false` in `tests/weave-alastor.nix`, or the check fails.
2. Merge it, update `patchwork-infra` in `jaspermayone/infra`, merge that too, and deploy alastor.

An earlier NixOS generation is a stopgap only. Choose one from before step 8 of the rollout, because later ones have AD on. It stays until the next deploy, and that deploy turns AD on again unless step 2 is done. A generation from before step 8 also turns AD on again on staging and mounts the password there. That password is the old one, which no longer works after the rotation.

The link replaced the local Weave password of each linked person with a random value. The roll-back does not bring the old password back:

| Person | After the roll-back |
|---|---|
| Linked, not an admin | Signs in with email links and passkeys, as before. |
| Linked admin | Signs in with a passkey, or with an email link and the second factor. The old Weave password does not work, and the AD password does not work in Weave. `/password` asks for the current Weave password, which nobody knows. A superadmin or owner who outranks them sets a new one on the user form in the admin panel. For an owner, use the audited Weave console. |
| Not linked | No change. |

The AD password stays as the person set it. VPN, SSH and Entra keep using it. The link (`directory_linked_at`, `directory_object_guid`) stays in the database. When AD is on again, the AD password works again. To remove the link of one person, set both columns to `NULL` in the audited Weave console.
