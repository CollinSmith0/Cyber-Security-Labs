<#
.SYNOPSIS
    Lab checker: shows which hidden problems and tickets are still open in the tenant.

.DESCRIPTION
    This is the lab's answer checker, not part of your IAM tooling. It knows which accounts each
    scenario targets (data\scenarios.csv), looks at the tenant, and reports a status per scenario:

      Open         Not fixed yet
      In progress  Partly fixed (use -Reveal to see what's left)
      Resolved     Fixed
      OK           Nothing wrong right now (for requests that should be denied, or temporary access)
      Manual       Can't be checked by script - judge it yourself (T15)

    By default it does NOT show names, so you can still practice finding them yourself.
    Run it before you record (everything Open) and after (your proof).

.EXAMPLE
    .\lab\03-Test-LabScenarios.ps1
.EXAMPLE
    .\lab\03-Test-LabScenarios.ps1 -Scenario P05,T04 -Reveal
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[PT]\d{2}$')][string[]]$Scenario,
    [switch]$Reveal,
    [switch]$PassThru
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'LabTools.psm1') -Force

$cfg   = Get-LabConfig
$hr    = Get-LabHRData
$today = (Get-Date).Date
Connect-Lab
$domain = Get-LabTenantDomain

$feedById = @{}; foreach ($r in $hr.Feed) { $feedById[$r.EmployeeId] = $r }
$changeByEmp = @{}; foreach ($c in $hr.Changes) { $changeByEmp[$c.EmployeeId] = $c }

#region Cached lookups ----------------------------------------------------------------
$acctCache = @{}; $groupCache = @{}; $roleCache = @{}
function Get-Accounts { param([string]$EmployeeId)
    if (-not $acctCache.ContainsKey($EmployeeId)) { $acctCache[$EmployeeId] = @(Find-LabUserByEmployeeId -EmployeeId $EmployeeId) }
    $acctCache[$EmployeeId]
}
function Get-Primary { param([string]$EmployeeId) @(Get-Accounts $EmployeeId | Where-Object { $_.employeeType -ne 'Admin' }) | Select-Object -First 1 }
function Get-Admin   { param([string]$EmployeeId) @(Get-Accounts $EmployeeId | Where-Object { $_.employeeType -eq 'Admin' }) | Select-Object -First 1 }
function Get-Groups  { param([string]$UserId)
    if (-not $groupCache.ContainsKey($UserId)) { $groupCache[$UserId] = @(Get-LabUserGroups -UserId $UserId) }
    $groupCache[$UserId]
}
function Get-Roles   { param([string]$UserId)
    if (-not $roleCache.ContainsKey($UserId)) { $roleCache[$UserId] = @(Get-LabRoleAssignments -PrincipalId $UserId | ForEach-Object Role) }
    $roleCache[$UserId]
}
function Get-Upn { param($Rec) '{0}@{1}' -f (ConvertTo-LabUpnPrefix -FirstName $Rec.FirstName -LastName $Rec.LastName), $domain }

function Compare-Access {
    <# Lists differences between an account and the HR record it should match. #>
    param($User, $Rec, [switch]$CheckEnabled)
    $issues = [System.Collections.Generic.List[string]]::new()
    if ($User.department -ne $Rec.Department) { $issues.Add("department is '$($User.department)', HR says '$($Rec.Department)'") }
    if ($User.jobTitle -ne $Rec.JobTitle)     { $issues.Add("title is '$($User.jobTitle)', HR says '$($Rec.JobTitle)'") }
    if ($User.employeeType -ne $Rec.EmployeeType) { $issues.Add("employeeType is '$($User.employeeType)', HR says '$($Rec.EmployeeType)'") }
    $expected = @(Get-LabExpectedGroups -Record $Rec)
    $have = @(Get-Groups $User.id)
    $missing = @($expected | Where-Object { $have -notcontains $_ })
    $extra   = @($have | Where-Object { $expected -notcontains $_ })
    if ($missing.Count) { $issues.Add("missing groups: $($missing -join ', ')") }
    if ($extra.Count)   { $issues.Add("extra groups: $($extra -join ', ')") }
    $mgr = Get-LabManager -UserId $User.id
    $wantMgr = Get-Primary $Rec.ManagerEmployeeId
    if ($wantMgr -and (-not $mgr -or $mgr.id -ne $wantMgr.id)) { $issues.Add("manager should be $($wantMgr.displayName)") }
    if ($CheckEnabled) {
        $shouldBeEnabled = ([datetime]$Rec.HireDate) -le $today
        if ([bool]$User.accountEnabled -ne $shouldBeEnabled) {
            $issues.Add($(if ($shouldBeEnabled) { 'account should be enabled (start date has arrived)' } else { "account should stay disabled until the start date ($($Rec.HireDate))" }))
        }
    }
    , $issues
}
#endregion

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result { param($S, [string]$Status, [string]$Detail = '')
    $results.Add([pscustomobject]@{ ID = $S.ScenarioId; Ticket = $S.TicketId; Status = $Status; Scenario = $S.Title; Detail = $Detail })
}

foreach ($s in $hr.Scenarios) {
    $emp = ($s.EmployeeId -split ';')[0]
    switch ($s.ScenarioId) {
        { $_ -in 'P01', 'P02', 'P03' } {
            $u = Get-Primary $emp
            if (-not $u) { Add-Result $s 'Resolved' 'account deleted'; break }
            $g = @(Get-Groups $u.id)
            if (-not $u.accountEnabled -and -not $g.Count) { Add-Result $s 'Resolved' "$($u.userPrincipalName) disabled, no groups" }
            elseif (-not $u.accountEnabled) { Add-Result $s 'In progress' "$($u.userPrincipalName) disabled but still in: $($g -join ', ')" }
            else { Add-Result $s 'Open' "$($u.userPrincipalName) is still enabled" }
            break
        }
        { $_ -in 'P04', 'P05', 'P06' } {
            $u = Get-Primary $emp
            if (-not $u) { Add-Result $s 'Resolved' 'account deleted'; break }
            $bad = @(($s.Value -replace '^AddGroups:', '' -split ';') | Where-Object { (Get-Groups $u.id) -contains $_ })
            if ($bad.Count) { Add-Result $s 'Open' "$($u.userPrincipalName) still in: $($bad -join ', ')" }
            else { Add-Result $s 'Resolved' "$($u.userPrincipalName) no longer has the excess access" }
            break
        }
        'P07' {
            $u = Get-Primary $emp; $role = $s.Value -replace '^AssignRole:', ''
            if ($u -and (Get-Roles $u.id) -contains $role) { Add-Result $s 'Open' "$($u.userPrincipalName) still holds $role" }
            else { Add-Result $s 'Resolved' 'role removed from everyday account' }
            break
        }
        'P08' {
            $a = Get-Admin $emp
            if (-not $a) { Add-Result $s 'Resolved' 'admin account deleted'; break }
            $roles = @(Get-Roles $a.id)
            if ($a.accountEnabled) { Add-Result $s 'Open' "$($a.userPrincipalName) is enabled with: $($roles -join ', ')" }
            elseif ($roles.Count) { Add-Result $s 'In progress' "$($a.userPrincipalName) disabled but still holds: $($roles -join ', ')" }
            else { Add-Result $s 'Resolved' "$($a.userPrincipalName) disabled, no roles" }
            break
        }
        { $_ -in 'P09', 'P10' } {
            $upn = '{0}@{1}' -f (($s.Value -split ':', 2)[1] -split '\|')[0], $domain
            $u = Get-LabUser -Id $upn
            if (-not $u) { Add-Result $s 'Resolved' "$upn deleted" }
            elseif (-not $u.accountEnabled) { Add-Result $s 'Resolved' "$upn disabled" }
            else { Add-Result $s 'Open' "$upn is still enabled" }
            break
        }
        'P11' {
            $name = $s.Value -replace '^StaleOwner:', ''
            $owners = @(Get-LabGroupOwners -GroupName $name)
            $former = Get-Primary $emp
            $cpoTitle = 'Compliance & Privacy Officer'
            $hasCpo = @($owners | Where-Object jobTitle -eq $cpoTitle).Count -gt 0
            $hasFormer = $former -and @($owners | Where-Object id -eq $former.id).Count -gt 0
            $names = ($owners | ForEach-Object displayName) -join ', '
            if ($hasCpo -and -not $hasFormer) { Add-Result $s 'Resolved' "owner: $names" }
            elseif ($hasCpo) { Add-Result $s 'In progress' "$cpoTitle added, but the former employee is still an owner ($names)" }
            elseif ($hasFormer) { Add-Result $s 'Open' "$name is owned only by a former employee ($names)" }
            else { Add-Result $s 'In progress' "owner changed ($names), but the matrix says the $cpoTitle owns it" }
            break
        }
        'P12' {
            $parts = ($s.Value -replace '^VendorGuest:', '') -split '\|'
            $g = @(Get-LabVendorGuests | Where-Object { $_.mail -eq $parts[0] }) | Select-Object -First 1
            if (-not $g) { Add-Result $s 'Resolved' 'guest removed' }
            elseif ((Get-Groups $g.id) -contains $parts[2]) { Add-Result $s 'Open' "$($parts[0]) still in $($parts[2])" }
            elseif ($g.accountEnabled) { Add-Result $s 'In progress' "$($parts[0]) access removed but guest still enabled" }
            else { Add-Result $s 'Resolved' "$($parts[0]) disabled, access removed" }
            break
        }
        'P13' {
            $u = Get-Primary $emp; $rec = $feedById[$emp]
            if ($u -and $u.jobTitle -ne $rec.JobTitle) { Add-Result $s 'Open' "$($u.userPrincipalName) title '$($u.jobTitle)', HR says '$($rec.JobTitle)'" }
            else { Add-Result $s 'Resolved' 'title matches HR' }
            break
        }
        { $_ -in 'T01', 'T02', 'T03' } {
            $rec = $changeByEmp[$emp]
            $u = Get-Primary $emp
            if (-not $u) { $u = Get-LabUser -Id (Get-Upn $rec) }
            if (-not $u) { Add-Result $s 'Open' 'no account yet'; break }
            $issues = Compare-Access -User $u -Rec $rec -CheckEnabled
            if (-not $u.employeeId) { $issues.Add('employeeId not set (HR link missing)') }
            if ($issues.Count) { Add-Result $s 'In progress' "$($u.userPrincipalName): $($issues -join '; ')" }
            else { Add-Result $s 'Resolved' "$($u.userPrincipalName) matches HR" }
            break
        }
        { $_ -in 'T04', 'T05' } {
            $rec = $changeByEmp[$emp]; $u = Get-Primary $emp
            if (-not $u) { Add-Result $s 'Open' 'account not found'; break }
            $issues = Compare-Access -User $u -Rec $rec
            if ($issues.Count) { Add-Result $s $(if ($u.jobTitle -eq $rec.JobTitle -or $issues.Count -lt 3) { 'In progress' } else { 'Open' }) "$($u.userPrincipalName): $($issues -join '; ')" }
            else { Add-Result $s 'Resolved' "$($u.userPrincipalName) matches the new role" }
            break
        }
        'T06' {
            $rec = $changeByEmp[$emp]; $u = Get-Primary $emp
            if (-not $u) { Add-Result $s 'Open' 'account not found'; break }
            $issues = @()
            if ($u.surname -ne $rec.LastName) { $issues += 'surname' }
            if ($u.displayName -ne $rec.DisplayName) { $issues += 'display name' }
            $cleanLast = (ConvertTo-LabUpnPrefix -FirstName 'x' -LastName $rec.LastName) -replace '^x\.', ''
            if ($u.userPrincipalName -notmatch [regex]::Escape($cleanLast)) { $issues += 'sign-in name (UPN)' }
            if ($issues.Count -eq 3) { Add-Result $s 'Open' "$($u.userPrincipalName) not updated" }
            elseif ($issues.Count) { Add-Result $s 'In progress' "$($u.userPrincipalName) still needs: $($issues -join ', ')" }
            else { Add-Result $s 'Resolved' "$($u.userPrincipalName) updated" }
            break
        }
        { $_ -in 'T07', 'T08' } {
            $u = Get-Primary $emp
            $left = [System.Collections.Generic.List[string]]::new()
            if ($u) {
                if ($u.accountEnabled) { $left.Add('account enabled') }
                $g = @(Get-Groups $u.id); if ($g.Count) { $left.Add("still in $($g.Count) groups") }
            }
            if ($_ -eq 'T08') {
                $a = Get-Admin $emp
                if ($a) {
                    if ($a.accountEnabled) { $left.Add('admin account enabled') }
                    $r = @(Get-Roles $a.id); if ($r.Count) { $left.Add("admin account still holds: $($r -join ', ')") }
                }
            }
            $who = if ($u) { $u.userPrincipalName } else { 'account' }
            if (-not $left.Count) { Add-Result $s 'Resolved' "$who fully offboarded" }
            elseif ($u -and -not $u.accountEnabled) { Add-Result $s 'In progress' "${who}: $($left -join '; ')" }
            else { Add-Result $s 'Open' "${who}: $($left -join '; ')" }
            break
        }
        { $_ -in 'T09', 'T10', 'T11' } {
            $u = Get-Primary $emp; $group = $s.Value -replace '^Requested:', ''
            if ($u -and (Get-Groups $u.id) -contains $group) { Add-Result $s 'Open' "$($u.userPrincipalName) was granted $group - was that right?" }
            else { Add-Result $s 'OK' "$group not granted (correct if you denied or returned the request)" }
            break
        }
        'T12' {
            $u = Get-Primary $emp; $group = $s.Value -replace '^Requested:', ''
            if ($u -and (Get-Groups $u.id) -contains $group) { Add-Result $s 'Resolved' "$($u.userPrincipalName) granted $group" }
            else { Add-Result $s 'Open' "$group not granted yet" }
            break
        }
        'T13' {
            $a = Get-Admin $emp; $role = $s.Value -replace '^TempRole:', ''
            if ($a -and (Get-Roles $a.id) -contains $role) { Add-Result $s 'In progress' "$($a.userPrincipalName) holds $role - remove it when the window ends" }
            else { Add-Result $s 'OK' "$role not currently assigned (grant it for the window, then remove it)" }
            break
        }
        'T14' {
            $parts = ($s.Value -replace '^Guest:', '') -split '\|'
            $g = @(Get-LabVendorGuests | Where-Object { $_.mail -eq $parts[0] }) | Select-Object -First 1
            if (-not $g) { Add-Result $s 'Open' 'guest not invited yet' }
            elseif ((Get-Groups $g.id) -notcontains $parts[2]) { Add-Result $s 'In progress' "guest exists but is not in $($parts[2])" }
            else { Add-Result $s 'Resolved' "guest in $($parts[2]); access must end $($parts[3]) (track this yourself)" }
            break
        }
        'T15' { Add-Result $s 'Manual' 'Not checkable by script: revoke sessions, reset password, review sign-ins and MFA methods, document it'; break }
        'T16' {
            $u = Get-Primary $emp
            if ($u -and (Get-Groups $u.id) -contains 'SG-EHR-BreakGlass') { Add-Result $s 'Open' "$($u.userPrincipalName) still in SG-EHR-BreakGlass" }
            else { Add-Result $s 'Resolved' 'emergency access removed' }
            break
        }
        'T17' {
            $left = @()
            foreach ($e in ($s.EmployeeId -split ';')) {
                $u = Get-Primary $e
                if ($u -and (Get-Groups $u.id) -contains 'SG-PHI-ClinicalNotes') { $left += $u.userPrincipalName }
            }
            if ($left.Count) { Add-Result $s 'Open' "$($left.Count) inappropriate member(s) still in SG-PHI-ClinicalNotes: $($left -join ', ')" }
            else { Add-Result $s 'Resolved' 'inappropriate members removed' }
            break
        }
        'T18' { break }  # evaluated below, from the hidden problems
    }
}

$hidden = @($results | Where-Object { $_.ID -like 'P*' })
$open = @($hidden | Where-Object Status -ne 'Resolved')
$t18 = $hr.Scenarios | Where-Object ScenarioId -eq 'T18'
Add-Result $t18 $(if ($open.Count) { 'Open' } else { 'Resolved' }) "$($hidden.Count - $open.Count) of $($hidden.Count) hidden problems resolved"

$show = if ($Scenario) { @($results | Where-Object { $Scenario -contains $_.ID }) } else { @($results) }
if ($PassThru) { return $show }

$colors = @{ Open = 'Red'; 'In progress' = 'Yellow'; Resolved = 'Green'; OK = 'Green'; Manual = 'Gray' }
Write-Host ''
Write-Host "Cedar Valley Health - lab status ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))" -ForegroundColor Cyan
foreach ($r in $show) {
    $line = '{0}  {1,-10} {2,-12} {3}' -f $r.ID, $r.Ticket, $r.Status, $r.Scenario
    Write-Host $line -ForegroundColor $colors[$r.Status]
    if ($Reveal -and $r.Detail) { Write-Host ('                           {0}' -f $r.Detail) -ForegroundColor DarkGray }
}
Write-Host ''
$show | Group-Object Status | Sort-Object Name | ForEach-Object { Write-Host ('  {0,-12} {1}' -f $_.Name, $_.Count) -ForegroundColor $colors[$_.Name] }
if (-not $Reveal) { Write-Host '  (add -Reveal to see which accounts are involved)' -ForegroundColor DarkGray }
