<#
.SYNOPSIS
    Sets one Patchwork email signature on staff mailboxes in Exchange Online.
.DESCRIPTION
    Fallback only. The normal way is that each person copies a design from the
    signature page into Outlook (README.md).

    Exchange holds one signature for each mailbox that an admin can set, so
    this script sets one design and replaces the one that is there. It works
    only when roaming signatures are off in the tenant. The script checks this
    and never turns them off.

    It reads the people from ad/org.json (each person with "aliases") and the
    designs from signatures/*.html.
.PARAMETER Design
    The design to set.
.PARAMETER Identity
    Only these people (sam). Default: everybody.
.PARAMETER MakeDefault
    Add the signature to new mail and replies automatically.
.EXAMPLE
    Connect-ExchangeOnline
    ./Set-Signatures.ps1 -Design seam -Identity mayonej -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('running-stitch', 'seam', 'quilt-block', 'reply-thread')]
    [string]$Design,
    [string[]]$Identity,
    [switch]$MakeDefault,
    [string]$DataFile = (Join-Path $PSScriptRoot '../ad/org.json'),
    [string]$TemplateDir = (Join-Path $PSScriptRoot 'signatures')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertTo-Html([string]$Text) { [Net.WebUtility]::HtmlEncode($Text) }

# The primary address is the username. The first alias is the address that a
# person gives out (jasper@), so the signature shows that one.
function Get-SignatureHtml($User) {
    $alias = @($User.aliases) | Select-Object -First 1
    $local = if ($alias) { $alias } else { $User.sam }
    $p = $User.PSObject.Properties['pronouns']
    $span = if ($p -and $p.Value) {
        ' <span style="font-size:13px;font-weight:normal;color:#5d5584;">' + (ConvertTo-Html $p.Value) + '</span>'
    } else { '' }
    $html = Get-Content -Raw (Join-Path $TemplateDir "$Design.html")
    $html = $html.Replace('{{name}}', (ConvertTo-Html "$($User.givenName) $($User.surname)"))
    $html = $html.Replace('{{title}}', (ConvertTo-Html $User.title))
    $html = $html.Replace('{{email}}', (ConvertTo-Html "$local@$($org.upnSuffix)"))
    $html.Replace('{{pronouns}}', $span).Trim()
}

$org = Get-Content -Raw $DataFile | ConvertFrom-Json
$people = @($org.users | Where-Object { $_.kind -eq 'person' -and $_.PSObject.Properties['aliases'] })
if ($Identity) {
    $unknown = @($Identity | Where-Object { $_ -notin $people.sam })
    if ($unknown.Count) { throw "Not a person with a mailbox in org.json: $($unknown -join ', ')" }
    $people = @($people | Where-Object { $_.sam -in $Identity })
}

if (-not (Get-OrganizationConfig).PostponeRoamingSignaturesUntilLater) {
    throw 'Roaming signatures are on, so Outlook ignores the signature that an admin sets. Use the signature page (README.md). To turn roaming signatures off for the whole tenant: Set-OrganizationConfig -PostponeRoamingSignaturesUntilLater $true'
}

foreach ($u in $people) {
    $upn = "$($u.sam)@$($org.upnSuffix)"
    if (-not (Get-Mailbox -Identity $upn -ErrorAction SilentlyContinue)) {
        Write-Host "REPORT  $upn has no mailbox yet. Run this again after the account syncs and has a license."
        continue
    }
    if ($PSCmdlet.ShouldProcess($upn, "Replace the signature with $Design")) {
        $set = @{ Identity = $upn; SignatureHtml = (Get-SignatureHtml $u) }
        if ($MakeDefault) { $set.AutoAddSignature = $true; $set.AutoAddSignatureOnReply = $true }
        Set-MailboxMessageConfiguration @set
        Write-Host "SET     $upn  $Design"
    }
}
