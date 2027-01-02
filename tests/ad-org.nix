# Checks ad/org.json, and runs ad/converge.ps1 against the in-memory directory
# in tests/ad. `hosts` is the list of nixosConfigurations: every NixOS host
# must be in org.json's linuxHosts, so it gets its lnx-<host>-* groups.
{ pkgs, hosts }:
let
  inherit (pkgs) lib;
  org = builtins.fromJSON (builtins.readFile ../ad/org.json);

  ouPaths = map (o: o.path) org.ous;
  sams = map (u: u.sam) org.users;
  roleNames = map (g: g.name) org.roleGroups;
  people = builtins.filter (u: u.kind == "person") org.users;
  disabled = map (u: u.sam) (builtins.filter (u: u.kind == "disabled") org.users);
  dupes = l: lib.unique (builtins.filter (x: lib.count (y: y == x) l > 1) l);

  # The UPN that converge.ps1 manages for each user. "upn" is the part
  # before the @ and defaults to "sam". Admin accounts keep the domain.
  creates = u: !(u ? create) || u.create;
  # The suffix: the user's own, else the nearest OU on its path that sets
  # one, else org.upnSuffix. Same rule as Get-UpnSuffixFor in converge.ps1.
  ouSuffix =
    path:
    let
      parts = lib.splitString "/" path;
      prefixes = lib.reverseList (
        lib.genList (i: lib.concatStringsSep "/" (lib.take (i + 1) parts)) (builtins.length parts)
      );
      found = builtins.filter (p: p != null) (
        map (
          p:
          let
            o = lib.findFirst (x: x.path == p && x ? upnSuffix) null org.ous;
          in
          if o == null then null else o.upnSuffix
        ) prefixes
      );
    in
    if found == [ ] then org.upnSuffix else builtins.head found;
  suffixOf = u: u.upnSuffix or (ouSuffix u.ou);
  upnOf =
    u:
    let
      local = u.upn or u.sam;
    in
    if u.kind == "person" || (u.kind == "service" && u ? upn) then
      "${local}@${suffixOf u}"
    else if u.kind == "admin" && creates u then
      "${local}@${org.domain}"
    else
      null;
  upns = builtins.filter (x: x != null) (map upnOf org.users);

  # Email addresses. "aliases" on a person lists the other addresses of that
  # person, as the part before the @. converge.ps1 writes them to mail and
  # proxyAddresses, and Entra Cloud Sync reads them. The primary address is the
  # UPN. An address must belong to one account only.
  aliasPattern = "[a-z0-9]([a-z0-9._-]*[a-z0-9])?";
  aliasUsers = builtins.filter (u: u ? aliases) org.users;
  aliasesOf = u: if builtins.isList (u.aliases or null) then u.aliases else [ ];
  addressesOf =
    u:
    # A "mail" that org.json sets by hand is an address too.
    lib.optional (builtins.isString (u.mail or null)) u.mail
    ++ lib.optionals (upnOf u != null) (
      [ (upnOf u) ] ++ map (a: "${toString a}@${suffixOf u}") (aliasesOf u)
    );
  # Unique for each user: a mail or an alias that is the user's own UPN is
  # one address, not two.
  addresses = lib.concatMap (u: lib.unique (map lib.toLower (addressesOf u))) org.users;
  addressErrors =
    lib.concatMap (
      u:
      lib.optional (!builtins.isList u.aliases) "${u.sam}: aliases must be a list"
      ++
        lib.optional (u.kind != "disabled" && (u.kind != "person" || suffixOf u != org.upnSuffix))
          "${u.sam}: aliases is only for a person with a ${org.upnSuffix} UPN. A sponsored project keeps its mail on Google and must not get proxyAddresses."
      ++ lib.optional (u ? mail) "${u.sam}: aliases sets mail to the UPN, so remove mail"
      ++ map (a: "${u.sam}: alias ${toString a} must be the part before the @, in lower case") (
        builtins.filter (a: !builtins.isString a || builtins.match aliasPattern a == null) (aliasesOf u)
      )
    ) aliasUsers
    ++ lib.optional (
      dupes addresses != [ ]
    ) "an email address (UPN, alias or mail) is on two users: ${toString (dupes addresses)}";

  # Password policies. Every account that is not disabled must get a PSO
  # through a role group, so no account falls to the default by mistake.
  psos = org.passwordPolicy.psos;
  psoGroups = lib.concatMap (p: p.appliesTo) psos;
  memberOf = sam: map (g: g.name) (builtins.filter (g: lib.elem sam g.members) org.roleGroups);
  checkPolicy =
    name: p:
    lib.optional (
      p ? lockoutDurationMinutes
      && p ? lockoutObservationWindowMinutes
      && p.lockoutDurationMinutes != 0
      && p.lockoutObservationWindowMinutes > p.lockoutDurationMinutes
    ) "${name}: lockoutObservationWindowMinutes is longer than lockoutDurationMinutes";

  # Names that resolve to well-known security principals. AD refuses them as
  # sAMAccountNames ("The specified account already exists").
  reservedSams = [
    "service"
    "system"
    "network"
    "interactive"
    "batch"
    "anonymous"
    "everyone"
    "administrator"
    "administrators"
    "users"
    "guests"
    "guest"
    "krbtgt"
  ];

  # Tiering: the silo, its policies and JIT.
  tiering = org.tiering or null;
  adminSams = map (u: u.sam) (builtins.filter (u: u.kind == "admin") org.users);
  tieringErrors =
    if tiering == null then
      [ ]
    else
      let
        jit = tiering.jit;
        policies = builtins.filter (p: p != null) [
          tiering.userPolicy
          tiering.computerPolicy
          (tiering.servicePolicy or null)
        ];
        policyNames = map (p: p.name) policies;
      in
      lib.optional (
        dupes (policyNames ++ [ tiering.silo ]) != [ ]
      ) "tiering: the silo and the policies need different names"
      ++ lib.optional (!builtins.isBool tiering.enforce) "tiering.enforce must be true or false"
      ++ lib.optional (
        tiering.computerPolicy ? tgtMinutes
      ) "tiering.computerPolicy: Microsoft says not to set a TGT lifetime for computers"
      ++ lib.concatMap (
        p:
        lib.optional (
          p ? tgtMinutes && (p.tgtMinutes < 45 || p.tgtMinutes > 600)
        ) "${p.name}: tgtMinutes must be 45 to 600 (AD minimum, domain maximum)"
      ) policies
      ++ lib.optional (
        !(tiering.userPolicy.deviceInSilo or false)
      ) "tiering.userPolicy: deviceInSilo must be true, or the silo protects nothing"
      ++ map (u: "tiering.users: ${u} is not an admin account in users") (
        builtins.filter (u: !lib.elem u adminSams) tiering.users
      )
      ++ map (u: "tiering.users: ${u} is the built-in Administrator, which policies never apply to") (
        builtins.filter (u: lib.toLower u == "administrator") tiering.users
      )
      ++ map (c: "tiering.computers: ${c} must be the computer name in capitals, without the $") (
        builtins.filter (c: lib.hasSuffix "$" c || lib.toUpper c != c) tiering.computers
      )
      ++ lib.optional (
        dupes (tiering.users ++ tiering.computers) != [ ]
      ) "tiering: duplicate silo members"
      ++ lib.optional (
        jit.group != org.privileged.tier0Group
      ) "tiering.jit.group must be privileged.tier0Group"
      ++ map (g: "tiering.jit: ${g} is not a role group") (
        builtins.filter (g: !lib.elem g roleNames) [
          jit.group
          jit.eligible
        ]
      )
      ++ lib.optional (
        jit.defaultHours < 1 || jit.defaultHours > jit.maxHours || jit.maxHours > 4
      ) "tiering.jit: need 1 <= defaultHours <= maxHours <= 4 (decision 6 in TIERING.md)"
      ++ lib.optional (
        (jit.removeStanding or false) && !jit.enabled
      ) "tiering.jit.removeStanding needs tiering.jit.enabled";

  # Delegation: rights below Domain Admins (converge.ps1 Sync-Delegation).
  delegation = org.delegation or null;
  resourceNames = map (g: g.name) org.resourceGroups;
  rightsTemplates = [
    "user-helpdesk"
    "computer-admin"
    "weave-password"
    "weave-members"
  ];
  # Service accounts that converge.ps1 creates. A grant with "principal"
  # must name one of these.
  serviceSams = map (u: u.sam) (builtins.filter (u: u.kind == "service" && creates u) org.users);
  # OUs that another system owns ("managed": false, Users/Members).
  unmanagedOUList = builtins.filter (o: (o.managed or true) == false) org.ous;
  unmanagedOUs = map (o: o.path) unmanagedOUList;
  # Weave public ids: PWL, one digit, nine upper-case hex digits (the weave
  # repo, User.p_id_format). The prod forest takes prod ids only, not SPWL.
  weaveIdRe = "PWL[0-9][A-F0-9]{9}";
  weaveIds = map (u: u.weaveId) (builtins.filter (u: (u.weaveId or null) != null) org.users);
  # True when OU path a is b or below b.
  atOrBelow = a: b: a == b || lib.hasPrefix "${b}/" a;
  delegationErrors =
    if delegation == null then
      [ ]
    else
      let
        inherit (delegation) grants deny noDelegation;
        denyOUs = lib.concatMap (d: d.ous) deny;
        # A deny for principal p on OU m covers n when n is m or below m.
        deniedAt = n: p: lib.any (d: lib.elem p d.principals && lib.any (m: atOrBelow n m) d.ous) deny;
        principals = resourceNames ++ roleNames ++ sams;
        mustProtect = [
          "Admin-Accounts"
          "Service-Accounts"
          "Disabled"
        ];
        # Who gets the grant: a domain local group, or one service account.
        whoOf = g: g.group or (g.principal or "<no group or principal>");
        # The owner ("owner") of the unmanaged OU that ou is in, or null.
        ownerAt =
          ou:
          let
            o = lib.findFirst (x: atOrBelow ou x.path) null unmanagedOUList;
          in
          if o == null then null else (o.owner or null);
        # Every grantee must have the deny on these OUs, so a right on a
        # parent OU later cannot reach an admin, a service account or a
        # Tier 0 server.
        mustDeny = [
          "Admin-Accounts"
          "Service-Accounts"
        ]
        ++ lib.optional (tiering != null && tiering ? serverOU) tiering.serverOU;
      in
      map (g: "delegation.grants: a grant needs exactly one of group and principal") (
        builtins.filter (g: (g ? group) == (g ? principal)) grants
      )
      ++ map (
        g:
        "delegation.grants: ${g.group} is not a resource group. AGDLP: only domain local groups get rights."
      ) (builtins.filter (g: g ? group && !lib.elem g.group resourceNames) grants)
      ++
        map
          (
            g:
            "delegation.grants: ${g.group} on ${toString g.ous}: the grant is on or above an OU that another system owns (${toString unmanagedOUs}). Only that system's service account gets rights there."
          )
          (
            builtins.filter (
              g: g ? group && lib.any (ou: lib.any (n: atOrBelow ou n || atOrBelow n ou) unmanagedOUs) g.ous
            ) grants
          )
      ++ map (o: "ous: ${o.path} has \"managed\": false, so it needs \"owner\", a service account") (
        builtins.filter (o: !(o ? owner) || !lib.elem o.owner serviceSams) unmanagedOUList
      )
      ++ lib.concatMap (
        g:
        map (
          ou:
          "delegation.grants: ${g.principal} on ${ou}: only the owner of that OU (${toString (ownerAt ou)}) gets rights there"
        ) (builtins.filter (ou: ownerAt ou != null && ownerAt ou != g.principal) g.ous)
      ) (builtins.filter (g: g ? principal) grants)
      ++ map (g: "delegation.grants: ${whoOf g}: unknown rights template ${g.rights}") (
        builtins.filter (g: !lib.elem g.rights rightsTemplates) grants
      )
      ++ lib.concatMap (
        g:
        map (ou: "delegation.deny: ${whoOf g} has a grant, so it needs a deny on ${ou}") (
          builtins.filter (ou: !(deniedAt ou (whoOf g))) mustDeny
        )
      ) grants
      ++ lib.concatMap (
        g:
        lib.concatMap (
          ou:
          lib.optional (!lib.elem ou ouPaths) "delegation.grants: ${whoOf g}: OU ${ou} is not in ous"
          ++ map (n: "delegation.grants: ${whoOf g} on ${ou} is in or below ${n}, which is in noDelegation") (
            builtins.filter (n: atOrBelow ou n) noDelegation
          )
          ++ map (
            n:
            "delegation.grants: ${whoOf g} on ${ou} is inherited by ${n} (noDelegation). Add a deny for ${whoOf g} on ${n}."
          ) (builtins.filter (n: n != ou && atOrBelow n ou && !(deniedAt n (whoOf g))) noDelegation)
        ) g.ous
      ) grants
      ++ map (ou: "delegation: OU ${ou} is not in ous") (
        builtins.filter (ou: !lib.elem ou ouPaths) (denyOUs ++ noDelegation)
      )
      ++ map (ou: "delegation.deny: ${ou} must also be in noDelegation") (
        builtins.filter (ou: !lib.elem ou noDelegation) denyOUs
      )
      ++ map (ou: "delegation.noDelegation must list ${ou}") (
        builtins.filter (ou: !lib.elem ou noDelegation) mustProtect
      )
      ++ map (p: "delegation.deny: ${p} is not a group or user in org.json") (
        builtins.filter (p: !lib.elem p principals) (lib.concatMap (d: d.principals) deny)
      )
      ++ lib.concatMap (
        k:
        lib.optional (!lib.elem k.principal sams) "delegation.knownAces: ${k.principal} is not a user"
        ++ map (ou: "delegation.knownAces: ${k.principal}: OU ${ou} is not in ous") (
          builtins.filter (ou: !lib.elem ou ouPaths) k.ous
        )
      ) (delegation.knownAces or [ ])
      ++ map (s: "delegation.expectAdminCount: ${s} is not an admin account") (
        builtins.filter (s: !lib.elem s adminSams) (delegation.expectAdminCount or [ ])
      )
      ++ map (u: "${u.sam}: an admin account must be in Admin-Accounts/Tier0, Tier1 or Tier2") (
        builtins.filter (u: u.kind == "admin" && !lib.hasPrefix "Admin-Accounts/Tier" u.ou) org.users
      )
      ++ lib.optionals (tiering != null && tiering ? serverOU) (
        lib.optional (
          !lib.elem tiering.serverOU ouPaths
        ) "tiering.serverOU ${tiering.serverOU} is not in ous"
        ++ lib.optional (
          !lib.elem tiering.serverOU noDelegation
        ) "tiering.serverOU must be in delegation.noDelegation"
      );

  # Group names. Managed groups (roleGroups, resourceGroups) have plain names:
  # lower case words joined by hyphens, no GG-/DL- prefix. The lnx-<host>-*
  # host groups keep their template. sAMAccountName is one namespace for
  # users, groups and computers, and AD compares it without case, so a group
  # name must not match a user, a host, a built-in group or another group.
  lower = map lib.toLower;
  # Groups that must never get root on a lab host through hostGroupMembers:
  # every tier 0 group, the tier 1 and helpdesk groups, the delegated access
  # groups, and the groups in "privileged".
  privilegedForHosts = [
    org.privileged.tier0Group
    "tier1-admins"
    "tier2-helpdesk"
    "password-reset"
    "server-computer-admin"
  ]
  ++ org.privileged.groups
  ++ builtins.filter (n: lib.hasPrefix "tier0" n) (
    map (g: g.name) (org.roleGroups ++ org.resourceGroups)
  );
  managedGroups = org.roleGroups ++ org.resourceGroups;
  managedNames = map (g: g.name) managedGroups;
  hostNames =
    org.linuxHosts ++ org.retiredHosts ++ (if tiering == null then [ ] else tiering.computers);
  hostGroupNames = lib.concatMap (
    h: map (t: builtins.replaceStrings [ "{host}" ] [ h ] t.name) org.hostGroups
  ) (org.linuxHosts ++ org.retiredHosts);
  allGroupNames = managedNames ++ hostGroupNames;
  formerNames = lib.concatMap (g: g.formerNames or [ ]) managedGroups;
  plainName = n: builtins.match "[a-z0-9]+(-[a-z0-9]+)*" n != null && builtins.stringLength n <= 64;
  # Built-in and default groups of a Windows Server 2025 domain, lower case.
  builtinGroups = [
    "access control assistance operators"
    "account operators"
    "administrators"
    "allowed rodc password replication group"
    "backup operators"
    "cert publishers"
    "certificate service dcom access"
    "cloneable domain controllers"
    "cryptographic operators"
    "denied rodc password replication group"
    "dhcp administrators"
    "dhcp users"
    "distributed com users"
    "dnsadmins"
    "dnsupdateproxy"
    "domain admins"
    "domain computers"
    "domain controllers"
    "domain guests"
    "domain users"
    "enterprise admins"
    "enterprise key admins"
    "enterprise read-only domain controllers"
    "event log readers"
    "group policy creator owners"
    "guests"
    "hyper-v administrators"
    "iis_iusrs"
    "incoming forest trust builders"
    "key admins"
    "network configuration operators"
    "performance log users"
    "performance monitor users"
    "pre-windows 2000 compatible access"
    "print operators"
    "protected users"
    "ras and ias servers"
    "rds endpoint servers"
    "rds management servers"
    "rds remote access servers"
    "read-only domain controllers"
    "remote desktop users"
    "remote management users"
    "replicator"
    "schema admins"
    "server operators"
    "storage replica administrators"
    "terminal server license servers"
    "users"
    "windows authorization access group"
    "winrmremotewmiusers__"
  ];
  taken =
    lower sams
    ++ lower hostNames
    ++ builtinGroups
    ++ reservedSams
    ++ lower org.privileged.groups
    ++ lower (if tiering == null then [ ] else tiering.jit.standingGroups or [ ]);
  # Workspace group addresses from terraform/workspace. A user UPN or alias
  # must not be a group address, and a group must not take the local part of a
  # sponsored project's address (organizers@ is on two domains).
  workspaceEmails =
    map (m: builtins.replaceStrings [ "\${var.primary_domain}" ] [ org.upnSuffix ] (builtins.head m))
      (
        builtins.filter builtins.isList (
          builtins.split ''email[[:space:]]*=[[:space:]]*"([^"]+)"'' (
            builtins.readFile ../terraform/workspace/main.tf
          )
        )
      );
  # Shared mailboxes and lists in Exchange, from $SharedMailboxes and $Lists.
  # These are not in AD, so Build sees no conflict. Each entry must be one line:
  #   @{ Name = 'conduct'; ...; Aliases = @('coc', 'other'); ... }
  # An entry in the tables in another form fails here. An entry that code adds
  # outside the two tables is not read, so keep every address in them.
  exchangeScript = builtins.readFile ../exchange/setup-shared-addresses.ps1;
  exchangeFail =
    what: throw "exchange/setup-shared-addresses.ps1: tests/ad-org.nix cannot read ${what}";
  # The lines between `$<name> = @(` and the `)` on its own line.
  exchangeTable =
    name:
    let
      parts = lib.splitString "\n\$${name} = @(\n" exchangeScript;
    in
    if builtins.length parts != 2 || lib.hasInfix "\$${name} +=" exchangeScript then
      exchangeFail "the table \$${name}"
    else
      builtins.filter (l: builtins.match "[[:space:]]*(#.*)?" l == null) (
        lib.splitString "\n" (builtins.head (lib.splitString "\n)" (lib.last parts)))
      );
  exchangeLocalsOf =
    l:
    let
      name = builtins.match "[[:space:]]*@[{] Name = '([^']+)';.*[}]" l;
      aliases = builtins.match ".*; Aliases = @[(]('[^']+'(, '[^']+')*)[)].*" l;
    in
    if
      name == null
      || builtins.length (lib.splitString "@{" l) != 2
      || (aliases == null && lib.hasInfix "aliases" (lib.toLower l))
    then
      exchangeFail "this entry: ${l}"
    else
      name
      ++ lib.optionals (aliases != null) (
        map (lib.removeSuffix "'") (
          map (lib.removePrefix "'") (lib.splitString ", " (builtins.head aliases))
        )
      );
  exchangeEmails =
    if !lib.hasInfix "\n\$Domain = '${org.upnSuffix}'\n" exchangeScript then
      exchangeFail "\$Domain as ${org.upnSuffix}"
    else
      map (n: "${n}@${org.upnSuffix}") (
        lib.concatMap exchangeLocalsOf (exchangeTable "SharedMailboxes" ++ exchangeTable "Lists")
      );
  otherDomainLocals = map (e: builtins.head (lib.splitString "@" e)) (
    builtins.filter (e: !lib.hasSuffix "@${org.upnSuffix}" e) workspaceEmails
  );
  groupNameErrors =
    map (
      n:
      "group ${n}: use a plain name, lower case words joined by hyphens (board, tier0-admins), 64 characters or fewer"
    ) (builtins.filter (n: !plainName n) managedNames)
    ++ map (n: "group ${n}: lnx- is for the hostGroups templates") (
      builtins.filter (n: lib.hasPrefix "lnx-" n) managedNames
    )
    ++ map (t: "hostGroups: ${t.name} must stay lnx-{host}-<kind>") (
      builtins.filter (t: !lib.hasPrefix "lnx-{host}-" t.name) org.hostGroups
    )
    ++ lib.optional (
      dupes (lower allGroupNames) != [ ]
    ) "two groups have the same name (case does not matter): ${toString (dupes (lower allGroupNames))}"
    ++ map (
      n: "group ${n} has the name of a user, a host or a built-in group (sAMAccountName is one namespace)"
    ) (builtins.filter (n: lib.elem (lib.toLower n) taken) allGroupNames)
    ++ map (n: "group ${n} has the local part of a Workspace address on another domain") (
      builtins.filter (n: lib.elem (lib.toLower n) (lower otherDomainLocals)) managedNames
    )
    ++ map (a: "${a} (a UPN or an alias) is a Workspace group address") (
      builtins.filter (a: lib.elem a (lower workspaceEmails)) (lib.unique addresses)
    )
    ++ map (a: "${a} (a UPN, an alias or a mail) is a shared address in Exchange") (
      builtins.filter (a: lib.elem a (lower exchangeEmails)) (lib.unique addresses)
    )
    ++ lib.concatMap (
      g:
      lib.optional (
        g ? formerNames && !(builtins.isList g.formerNames)
      ) "${g.name}: formerNames must be a list"
    ) managedGroups
    ++ map (n: "formerNames: ${n} is the name of a current group or user") (
      builtins.filter (n: lib.elem (lib.toLower n) (lower (allGroupNames ++ sams))) formerNames
    )
    ++ lib.optional (
      dupes (lower formerNames) != [ ]
    ) "formerNames: ${toString (dupes (lower formerNames))} is listed twice";

  errors =
    tieringErrors
    ++ delegationErrors
    ++ groupNameErrors
    ++ addressErrors
    ++ map (g: "builtinAdministrator.removeFrom: ${g} is not in privileged.groups") (
      builtins.filter (g: !lib.elem g org.privileged.groups) (org.builtinAdministrator.removeFrom or [ ])
    )
    ++ lib.optional (dupes sams != [ ]) "duplicate users: ${toString (dupes sams)}"
    ++ map (s: "${s}: the sAMAccountName is a reserved Windows name") (
      builtins.filter (s: lib.elem (lib.toLower s) reservedSams) sams
    )
    ++ lib.optional (dupes roleNames != [ ]) "duplicate groups: ${toString (dupes roleNames)}"
    ++ lib.optional (dupes upns != [ ]) "duplicate UPNs: ${toString (dupes upns)}"
    ++ map (u: "${u.sam}: weaveId is only for a person (kind person)") (
      builtins.filter (u: u ? weaveId && u.kind != "person") org.users
    )
    ++
      map
        (
          u:
          "${u.sam}: weaveId ${u.weaveId} is not a Weave public id (PWL, a digit, nine upper-case hex digits)"
        )
        (
          builtins.filter (
            u: (u.weaveId or null) != null && builtins.match weaveIdRe u.weaveId == null
          ) org.users
        )
    ++ map (u: "${u.sam}: Users/Test is only for temporary accounts that are not in org.json") (
      builtins.filter (u: atOrBelow u.ou "Users/Test") org.users
    )
    ++ lib.optional (dupes weaveIds != [ ]) "duplicate weaveIds: ${toString (dupes weaveIds)}"
    ++ map (u: "${u.sam}: upn is the part before the @, without the @") (
      builtins.filter (u: u ? upn && lib.hasInfix "@" u.upn) org.users
    )
    ++ map (u: "${u.sam}: upn ${u.upn} is the sam of another user") (
      builtins.filter (u: u ? upn && u.upn != u.sam && lib.elem u.upn sams) org.users
    )
    ++ lib.optional (dupes (map (p: p.name) psos) != [ ]) "duplicate PSOs"
    ++ lib.optional (dupes (map (p: p.precedence) psos) != [ ]) "two PSOs have the same precedence"
    ++ checkPolicy "passwordPolicy.default" org.passwordPolicy.default
    ++ lib.concatMap (p: checkPolicy p.name p) psos
    ++ map (g: "a PSO applies to ${g}, which is not a role group") (
      builtins.filter (g: !lib.elem g roleNames) psoGroups
    )
    ++ map (u: "${u.sam}: no PSO applies. Add it to a group in passwordPolicy.psos.*.appliesTo") (
      builtins.filter (
        u: u.kind != "disabled" && !lib.any (g: lib.elem g psoGroups) (memberOf u.sam)
      ) org.users
    )
    ++ lib.concatMap (
      u:
      lib.optional (!lib.elem u.ou ouPaths) "${u.sam}: OU ${u.ou} is not in ous"
      ++ lib.optional (
        u ? manager && u.manager != null && !lib.elem u.manager sams
      ) "${u.sam}: manager ${u.manager} is not a user"
    ) org.users
    ++ lib.concatMap (
      u:
      lib.optional (!(org.divisions ? ${u.division})) "${u.sam}: unknown division ${u.division}"
      ++ lib.optional (
        org.divisions ? ${u.division} && !lib.elem u.department org.divisions.${u.division}
      ) "${u.sam}: ${u.department} is not a department of ${u.division}"
    ) people
    ++ lib.concatMap (
      g:
      map (m: "${g.name}: member ${m} is not a user") (builtins.filter (m: !lib.elem m sams) g.members)
      ++ map (m: "${g.name}: ${m} is disabled and must not be in a group") (
        builtins.filter (m: lib.elem m disabled) g.members
      )
    ) org.roleGroups
    ++ lib.concatMap (
      g:
      map (m: "${g.name}: member ${m} is not a role group") (
        builtins.filter (
          m: !lib.elem m roleNames && !((g.allowUserMembers or false) && lib.elem m sams)
        ) g.members
      )
    ) (org.hostGroups ++ org.resourceGroups)
    # "allowUserMembers": a resource group that also holds people directly
    # (vpn-users, until a role group fits). Only enabled person accounts: an
    # admin account in Protected Users cannot use MS-CHAPv2, and a disabled
    # account must not be in a group.
    ++ lib.concatMap (
      g:
      map (m: "${g.name}: member ${m} must be a role group or a person account") (
        builtins.filter (m: lib.elem m sams && !lib.elem m (map (u: u.sam) people)) g.members
      )
    ) (builtins.filter (g: g.allowUserMembers or false) org.resourceGroups)
    # hostGroupMembers.<host>.<kind>: extra members of one host's
    # lnx-<host>-<kind> group. A list of plain role groups, no duplicates,
    # and never a privileged group: lnx-<host>-admins is root on that host.
    ++ lib.concatLists (
      lib.mapAttrsToList (
        h: kinds:
        lib.optional (!lib.elem h org.linuxHosts) "hostGroupMembers: ${h} is not in linuxHosts"
        ++ lib.optional (!builtins.isAttrs kinds) "hostGroupMembers.${h} must be an object"
        ++ lib.concatLists (
          lib.mapAttrsToList (
            kind: members:
            lib.optional (
              !lib.elem "lnx-{host}-${kind}" (map (t: t.name) org.hostGroups)
            ) "hostGroupMembers.${h}: ${kind} is not a hostGroups kind"
            ++ (
              if !builtins.isList members then
                [ "hostGroupMembers.${h}.${kind} must be a list" ]
              else
                lib.optional (
                  dupes members != [ ]
                ) "hostGroupMembers.${h}.${kind} has duplicates: ${toString (dupes members)}"
                ++ map (m: "hostGroupMembers.${h}.${kind}: member ${m} is not a role group") (
                  builtins.filter (m: !lib.elem m roleNames) members
                )
                ++ map (m: "hostGroupMembers.${h}.${kind}: ${m} is a privileged group") (
                  builtins.filter (m: lib.elem (lib.toLower m) (lower privilegedForHosts)) members
                )
            )
          ) (if builtins.isAttrs kinds then kinds else { })
        )
      ) (org.hostGroupMembers or { })
    )
    ++ map (h: "${h} is in both linuxHosts and retiredHosts") (
      builtins.filter (h: lib.elem h org.linuxHosts) org.retiredHosts
    )
    ++ lib.optional (
      lib.sort lib.lessThan org.linuxHosts != lib.sort lib.lessThan hosts
    ) "linuxHosts (${toString org.linuxHosts}) must match nixosConfigurations (${toString hosts})";
in
if errors != [ ] then
  throw ("ad/org.json:\n  " + lib.concatStringsSep "\n  " errors)
else
  pkgs.runCommand "ad-org"
    {
      nativeBuildInputs = [ pkgs.powershell ];
      src = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../ad
          ./ad
        ];
      };
    }
    ''
      export HOME=$TMPDIR
      cp -r $src src && chmod -R u+w src
      pwsh -NoProfile -NonInteractive -File src/tests/ad/run.ps1
      touch $out
    ''
