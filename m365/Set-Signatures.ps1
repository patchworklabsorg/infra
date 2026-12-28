<#
.SYNOPSIS
    Adds the Patchwork email signatures to each staff mailbox in Exchange Online.
.DESCRIPTION
    Reads the people from ad/org.json and the designs from signatures/*.html.
    Each mailbox gets the designs as named signatures that the person can pick
    in Outlook. It does not change a signature that the person made, and it
    changes the default signature only with -MakeDefault.

    Run it again after you add a person. It covers every person in org.json
    who has "aliases" (a Microsoft 365 mailbox).

    Microsoft lists SignatureName, SignatureHtmlBody, DefaultSignature and
    DefaultSignatureOnReply but does not document them. So the script reads each mailbox back, and
    stops at the first one where Exchange did not keep the signatures.
.PARAMETER Identity
    Only these people (sam). Default: everybody.
.PARAMETER MakeDefault
    Use Running stitch for new mail and Reply thread for replies.
.PARAMETER Single
    Fallback: set one design through the documented SignatureHtml setting. It
    replaces the mailbox signature. It works only when roaming signatures are
    off in the tenant. The script checks this and never turns them off.
.EXAMPLE
    Connect-ExchangeOnline
    ./Set-Signatures.ps1 -Identity mayonej -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]]$Identity,
    [switch]$MakeDefault,
    [ValidateSet('running-stitch', 'seam', 'quilt-block', 'reply-thread')]
    [string]$Single,
    [string]$DataFile = (Join-Path $PSScriptRoot '../ad/org.json'),
    [string]$TemplateDir = (Join-Path $PSScriptRoot 'signatures')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$gifUrl = 'https://www.patchworklabs.org/email/stitch.gif'
$designs = [ordered]@{
    'running-stitch' = 'Patchwork: Running stitch'
    'seam'           = 'Patchwork: Seam'
    'quilt-block'    = 'Patchwork: Quilt block'
    'reply-thread'   = 'Patchwork: Reply thread'
}

function Get-Field($Object, [string]$Name) {
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value }
}

function ConvertTo-Html([string]$Text) { [Net.WebUtility]::HtmlEncode($Text) }

# The primary address is the username. The first alias is the address that a
# person gives out (jasper@), so the signature shows that one.
function Get-SignatureHtml($User, [string]$Design) {
    $alias = @($User.aliases) | Select-Object -First 1
    $local = if ($alias) { $alias } else { $User.sam }
    $pronouns = Get-Field $User 'pronouns'
    $span = if ($pronouns) {
        ' <span style="font-size:13px;font-weight:normal;color:#5d5584;">' + (ConvertTo-Html $pronouns) + '</span>'
    } else { '' }
    $html = Get-Content -Raw (Join-Path $TemplateDir "$Design.html")
    $html = $html.Replace('{{name}}', (ConvertTo-Html "$($User.givenName) $($User.surname)"))
    $html = $html.Replace('{{title}}', (ConvertTo-Html $User.title))
    $html = $html.Replace('{{email}}', (ConvertTo-Html "$local@$($org.upnSuffix)"))
    $html.Replace('{{pronouns}}', $span).Trim()
}

function Test-GifLive {
    try { (Invoke-WebRequest -Uri $gifUrl -Method Head -UseBasicParsing).StatusCode -eq 200 } catch { $false }
}

$org = Get-Content -Raw $DataFile | ConvertFrom-Json
$people = @($org.users | Where-Object { $_.kind -eq 'person' -and $_.PSObject.Properties['aliases'] })
if ($Identity) {
    $unknown = @($Identity | Where-Object { $_ -notin $people.sam })
    if ($unknown.Count) { throw "Not a person with a mailbox in org.json: $($unknown -join ', ')" }
    $people = @($people | Where-Object { $_.sam -in $Identity })
}

if ($Single -and -not (Get-OrganizationConfig).PostponeRoamingSignaturesUntilLater) {
    throw 'Roaming signatures are on, so Exchange ignores -Single. To turn them off for the whole tenant: Set-OrganizationConfig -PostponeRoamingSignaturesUntilLater $true'
}

# A signature with a missing image shows a broken picture to each recipient.
$use = if ($Single) { @($Single) } else { @($designs.Keys) }
if ('running-stitch' -in $use -and -not (Test-GifLive)) {
    if ($Single -or $MakeDefault) { throw "$gifUrl is not live, so Running stitch would show a broken image. Deploy the website first." }
    Write-Host "REPORT  $gifUrl is not live. Running stitch is skipped."
    $use = @($use | Where-Object { $_ -ne 'running-stitch' })
}

foreach ($u in $people) {
    $upn = "$($u.sam)@$($org.upnSuffix)"
    if (-not (Get-Mailbox -Identity $upn -ErrorAction SilentlyContinue)) {
        Write-Host "REPORT  $upn has no mailbox yet. Run this again after the account syncs and has a license."
        continue
    }

    if ($Single) {
        if ($PSCmdlet.ShouldProcess($upn, "Set the signature to $($designs[$Single])")) {
            $set = @{ Identity = $upn; SignatureHtml = (Get-SignatureHtml $u $Single) }
            if ($MakeDefault) { $set.AutoAddSignature = $true; $set.AutoAddSignatureOnReply = $true }
            Set-MailboxMessageConfiguration @set
            Write-Host "SET     $upn  $($designs[$Single])"
        }
        continue
    }

    $written = @()
    foreach ($d in $use) {
        if ($PSCmdlet.ShouldProcess($upn, "Add signature '$($designs[$d])'")) {
            Set-MailboxMessageConfiguration -Identity $upn -SignatureName $designs[$d] -SignatureHtmlBody (Get-SignatureHtml $u $d)
            $written += $d
        }
    }
    if ($written.Count) {
        # SignatureHtmlBody belongs to one named signature. SignatureHtml is the
        # old mailbox signature, so it does not prove anything here.
        $bodies = @($written | ForEach-Object {
                [string](Get-Field (Get-MailboxMessageConfiguration -Identity $upn -SignatureName $designs[$_]) 'SignatureHtmlBody')
            } | Where-Object { $_ -like "*$($u.surname)*" } | Select-Object -Unique)
        $list = Get-Field (Get-MailboxMessageConfiguration -Identity $upn) 'SignaturesList' | Out-String -Width 4096
        $listed = @($written | Where-Object { $list -like "*$($designs[$_])*" })
        if ($bodies.Count -ne $written.Count -and $listed.Count -ne $written.Count) {
            throw "$upn : Exchange shows $($bodies.Count) of $($written.Count) signatures, and lists $($listed.Count). Nobody after this person was changed. Look in Outlook first: they can be there. If not, use the signature page, or -Single. SignaturesList: $($list.Trim())"
        }
        Write-Host "SET     $upn  $($written.Count) signatures"
    }
    if ($MakeDefault -and $PSCmdlet.ShouldProcess($upn, 'Make Running stitch and Reply thread the defaults')) {
        Set-MailboxMessageConfiguration -Identity $upn -DefaultSignature $designs['running-stitch'] -DefaultSignatureOnReply $designs['reply-thread']
    }
}
