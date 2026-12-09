<#
.SYNOPSIS
    Builds (or resets) Cedar Valley Health in your Entra tenant, including the hidden problems.

.DESCRIPTION
    Full run (no -Scenario):
      1. Creates or updates every HR person's account to match data\hr_feed.csv (the baseline)
      2. Creates the ~45 groups from config\role-matrix.psd1 with their owners
      3. Gives everyone the access their role should have
      4. Creates adm- accounts for IT admins, the shared/service accounts and the vendor guest
      5. Removes anything left over from earlier ticket work (new-hire accounts, temp roles, guests)
      6. Plants the hidden problems and ticket setups (P01-P13, T16, T17)

    Scenario run (-Scenario P05,T04): resets only the people and objects those scenarios touch,
    then re-plants them. Use it to re-record one video without rebuilding everything.

    Safe to re-run. Supports -WhatIf (shows what would change, changes nothing).

.EXAMPLE
    .\lab\02-Initialize-Lab.ps1 -WhatIf     # dry run
.EXAMPLE
    .\lab\02-Initialize-Lab.ps1             # build or fully reset the lab
.EXAMPLE
    .\lab\02-Initialize-Lab.ps1 -Scenario P05,T04
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[PT]\d{2}$')]
    [string[]]$Scenario
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'LabTools.psm1') -Force
$script:Cmdlet = $PSCmdlet

$cfg   = Get-LabConfig
$hr    = Get-LabHRData
$today = (Get-Date).Date
if ($hr.Meta.AsOf -ne $today.ToString('yyyy-MM-dd')) {
    Write-Warning "HR data and tickets were generated for $($hr.Meta.AsOf). Ticket dates ('starts in 3 days') are relative to that day. To refresh, run: .\lab\01-New-LabData.ps1 -Force"
}

Connect-Lab
$domain = Get-LabTenantDomain
$stats  = [ordered]@{ UsersCreated = 0; UsersUpdated = 0; GroupsCreated = 0; MembersAdded = 0; MembersRemoved = 0; RolesChanged = 0; OwnersChanged = 0; Planted = 0; Removed = 0 }

$feedById = @{}; foreach ($r in $hr.Feed) { $feedById[$r.EmployeeId] = $r }
$allScen  = @{}; foreach ($s in $hr.Scenarios) { $allScen[$s.ScenarioId] = $s }
if ($Scenario) {
    foreach ($id in $Scenario) { if (-not $allScen.ContainsKey($id)) { throw "Unknown scenario '$id'. Valid IDs are in data\scenarios.csv." } }
    $scope = @($Scenario | ForEach-Object { $allScen[$_] })
} else {
    $scope = @($hr.Scenarios)
}
$full = -not $Scenario
$inScope = @{}; foreach ($s in $scope) { $inScope[$s.ScenarioId] = $s }

#region Helpers -------------------------------------------------------------------------
function Invoke-Step {
    <# Runs the action only if ShouldProcess allows it (-WhatIf / -Confirm aware). Returns the action's output. #>
    param([string]$Target, [string]$Action, [scriptblock]$Do)
    if ($script:Cmdlet.ShouldProcess($Target, $Action)) { & $Do }
}

function Get-PrimaryUpn { param($Rec) '{0}@{1}' -f (ConvertTo-LabUpnPrefix -FirstName $Rec.FirstName -LastName $Rec.LastName), $domain }
function Get-AdminUpn   { param($Rec) 'adm-{0}@{1}' -f (ConvertTo-LabUpnPrefix -FirstName $Rec.FirstName -LastName $Rec.LastName), $domain }

function Get-PrimaryAccount {
    param([string]$EmployeeId)
    @(Find-LabUserByEmployeeId -EmployeeId $EmployeeId | Where-Object { $_.employeeType -ne 'Admin' }) | Select-Object -First 1
}
function Get-AdminAccount {
    param([string]$EmployeeId)
    @(Find-LabUserByEmployeeId -EmployeeId $EmployeeId | Where-Object { $_.employeeType -eq 'Admin' }) | Select-Object -First 1
}

function Sync-Account {
    <#
    Creates or updates one account so its attributes match the given values.
    Returns the user's object id ($null in -WhatIf when the account does not exist yet).
    #>
    param([string]$Upn, [hashtable]$Attributes, $Existing)
    if (-not $Existing) { $Existing = Get-LabUser -Id $Upn }
    if (-not $Existing) {
        $body = $Attributes.Clone()
        $body.userPrincipalName = $Upn
        $body.mailNickname      = ($Upn -split '@')[0] -replace '[^A-Za-z0-9.\-_]', ''
        $body.passwordProfile   = @{ password = (New-LabPassword); forceChangePasswordNextSignIn = $true }
        $new = Invoke-Step $Upn 'Create user' { Invoke-LabGraph -Method POST -Uri 'v1.0/users' -Body $body }
        if ($new) { $stats.UsersCreated++; return $new.id }
        return $null
    }
    # Only send what actually differs (fewer writes, and no needless edits to privileged accounts).
    $patch = @{}
    foreach ($k in $Attributes.Keys) {
        if ("$($Existing.$k)" -ne "$($Attributes[$k])") { $patch[$k] = $Attributes[$k] }
    }
    if ($Existing.userPrincipalName -ne $Upn) { $patch.userPrincipalName = $Upn }
    if ($patch.Count) {
        Invoke-Step $Upn ("Reset to baseline: {0}" -f ($patch.Keys -join ', ')) {
            Invoke-LabGraph -Method PATCH -Uri ('v1.0/users/{0}' -f $Existing.id) -Body $patch | Out-Null
            $stats.UsersUpdated++
        }
    }
    $Existing.id
}

function Sync-Groups {
    <# Makes the user's SG- memberships exactly match $Expected. #>
    param([string]$UserId, [string]$Label, [string[]]$Expected)
    $current = @(Get-LabUserGroups -UserId $UserId)
    foreach ($g in $Expected) {
        if ($current -notcontains $g) {
            Invoke-Step $Label "Add to $g" { Add-LabGroupMember -GroupName $g -UserId $UserId; $stats.MembersAdded++ }
        }
    }
    foreach ($g in $current) {
        if ($Expected -notcontains $g) {
            Invoke-Step $Label "Remove from $g" { Remove-LabGroupMember -GroupName $g -UserId $UserId; $stats.MembersRemoved++ }
        }
    }
}

function Sync-Roles {
    <# Makes the user's directory roles exactly match $Expected. #>
    param([string]$UserId, [string]$Label, [string[]]$Expected = @())
    $current = @(Get-LabRoleAssignments -PrincipalId $UserId | ForEach-Object Role)
    foreach ($r in $Expected) {
        if ($current -notcontains $r) { Invoke-Step $Label "Assign role $r" { Add-LabRoleAssignment -PrincipalId $UserId -RoleName $r; $stats.RolesChanged++ } }
    }
    foreach ($r in $current) {
        if ($Expected -notcontains $r) { Invoke-Step $Label "Remove role $r" { Remove-LabRoleAssignment -PrincipalId $UserId -RoleName $r; $stats.RolesChanged++ } }
    }
}

function Get-BaselineGroups {
    <# Access a person holds in the baseline: their role's groups, even if their end date has passed (that's P02/P03). #>
    param($Rec)
    $view = [pscustomobject]@{ Department = $Rec.Department; JobTitle = $Rec.JobTitle; Location = $Rec.Location; EmployeeType = $Rec.EmployeeType; Status = $Rec.Status; EndDate = '' }
    @(Get-LabExpectedGroups -Record $view)
}

function Get-PersonAttributes {
    param($Rec, [bool]$Enabled)
    @{
        accountEnabled = $Enabled
        displayName    = $Rec.DisplayName
        givenName      = $Rec.FirstName
        surname        = $Rec.LastName
        department     = $Rec.Department
        jobTitle       = $Rec.JobTitle
        employeeId     = $Rec.EmployeeId
        employeeType   = $Rec.EmployeeType
        officeLocation = $Rec.Location
        companyName    = $cfg.CompanyName
        usageLocation  = $cfg.UsageLocation
    }
}

function Sync-SpecialAccount {
    <# Shared / service accounts: no employeeId, no HR record. Value format: prefix|Display Name|Department|Location|G1;G2 #>
    param([string]$Value)
    $parts = $Value -split '\|'
    $upn = '{0}@{1}' -f $parts[0], $domain
    $attrs = @{
        accountEnabled = $true; displayName = $parts[1]; department = $parts[2]; officeLocation = $parts[3]
        companyName = $cfg.CompanyName; usageLocation = $cfg.UsageLocation; jobTitle = 'Shared/Service Account'
    }
    $id = Sync-Account -Upn $upn -Attributes $attrs
    if ($id) {
        $groups = if ($parts.Count -gt 4 -and $parts[4]) { @($parts[4] -split ';') } else { @() }
        Sync-Groups -UserId $id -Label $upn -Expected $groups
    }
}

function Sync-VendorGuest {
    <# Value format: email|Display Name|Group #>
    param([string]$Value)
    $parts = $Value -split '\|'
    $guest = @(Get-LabVendorGuests | Where-Object { $_.mail -eq $parts[0] }) | Select-Object -First 1
    if (-not $guest) {
        $inv = Invoke-Step $parts[0] 'Invite vendor guest' {
            Invoke-LabGraph -Method POST -Uri 'v1.0/invitations' -Body @{
                invitedUserEmailAddress = $parts[0]; invitedUserDisplayName = $parts[1]
                inviteRedirectUrl = 'https://myapps.microsoft.com'; sendInvitationMessage = $false
            }
        }
        if (-not $inv) { return }
        $stats.UsersCreated++
        $guestId = $inv.invitedUser.id
    } else { $guestId = $guest.id }
    Invoke-Step $parts[0] 'Set guest attributes' {
        Invoke-LabRetry { Invoke-LabGraph -Method PATCH -Uri ('v1.0/users/{0}' -f $guestId) -Body @{ accountEnabled = $true; companyName = 'CareChart (vendor)'; department = 'External'; jobTitle = 'Vendor Support Engineer' } | Out-Null }
    }
    Sync-Groups -UserId $guestId -Label $parts[0] -Expected @($parts[2])
}

function Sync-GroupOwners {
    <# Makes the group's owners match $OwnerIds. Adds first, so the group never drops to zero owners. #>
    param($Entry, [string[]]$OwnerIds)
    $g = (Get-LabGroupMap)[$Entry.Name]
    if (-not $g) { return }
    $current = @(Get-LabGroupOwners -GroupName $Entry.Name | ForEach-Object id)
    foreach ($o in $OwnerIds) {
        if ($current -notcontains $o) {
            Invoke-Step $Entry.Name 'Add owner' { Add-LabGroupOwner -GroupName $Entry.Name -UserId $o; $stats.OwnersChanged++ }
        }
    }
    if (-not @($OwnerIds).Count) { return }   # never remove the last owner when we have nobody to replace them
    foreach ($o in $current) {
        if ($OwnerIds -notcontains $o) {
            Invoke-Step $Entry.Name 'Remove owner' { if (Remove-LabGroupOwner -GroupName $Entry.Name -UserId $o) { $stats.OwnersChanged++ } }
        }
    }
}
#endregion

#region 1. People: accounts and attributes ------------------------------------------------
$people = if ($full) { @($hr.Feed) } else {
    $ids = @($scope | ForEach-Object { $_.EmployeeId -split ';' } | Where-Object { $_ -and $feedById.ContainsKey($_) } | Sort-Object -Unique)
    @($ids | ForEach-Object { $feedById[$_] })
}
Write-Host "Step 1/6  Accounts for $($people.Count) HR people" -ForegroundColor Cyan
$idByEmp = @{}
$i = 0
foreach ($rec in $people) {
    $i++; Write-Progress -Activity 'Accounts' -Status $rec.DisplayName -PercentComplete (100 * $i / [math]::Max(1, $people.Count))
    $enabled = $rec.Status -eq 'Active'
    $existing = Get-PrimaryAccount -EmployeeId $rec.EmployeeId
    $id = Sync-Account -Upn (Get-PrimaryUpn $rec) -Attributes (Get-PersonAttributes $rec $enabled) -Existing $existing
    if ($id) { $idByEmp[$rec.EmployeeId] = $id }

    if ($cfg.AdminAccounts.ContainsKey($rec.JobTitle)) {
        $adm = Get-AdminAccount -EmployeeId $rec.EmployeeId
        $attrs = Get-PersonAttributes $rec $enabled
        $attrs.displayName = "$($rec.DisplayName) (Admin)"; $attrs.employeeType = 'Admin'
        $admId = Sync-Account -Upn (Get-AdminUpn $rec) -Attributes $attrs -Existing $adm
        if ($admId) {
            $roles = if ($enabled) { @($cfg.AdminAccounts[$rec.JobTitle]) } else { @() }
            Sync-Roles -UserId $admId -Label (Get-AdminUpn $rec) -Expected $roles
            Sync-Groups -UserId $admId -Label (Get-AdminUpn $rec) -Expected @()
        }
    }
}
Write-Progress -Activity 'Accounts' -Completed
#endregion

#region 2. Groups and owners ----------------------------------------------------------------
Write-Host 'Step 2/6  Groups and owners' -ForegroundColor Cyan
$catalog = @(Get-LabGroupCatalog)
$map = Get-LabGroupMap -Refresh
$ownerByTitle = @{}
foreach ($e in $catalog) {
    if (-not $ownerByTitle.ContainsKey($e.OwnerTitle)) {
        $ownerRec = @($hr.Feed | Where-Object { $_.JobTitle -eq $e.OwnerTitle -and $_.Status -eq 'Active' }) | Select-Object -First 1
        $ownerByTitle[$e.OwnerTitle] = if ($ownerRec) { if ($idByEmp.ContainsKey($ownerRec.EmployeeId)) { $idByEmp[$ownerRec.EmployeeId] } else { (Get-PrimaryAccount $ownerRec.EmployeeId).id } } else { $null }
    }
}
$created = $false
foreach ($e in $catalog) {
    if ($map.ContainsKey($e.Name)) { continue }
    $body = @{
        displayName     = $e.Name
        description     = ('[{0}] {1} - {2}' -f $cfg.LabTag, $e.Kind, $e.Description)
        mailEnabled     = $false
        mailNickname    = $e.Name -replace '[^A-Za-z0-9\-]', ''
        securityEnabled = $true
    }
    $ownerId = $ownerByTitle[$e.OwnerTitle]
    if ($ownerId) { $body['owners@odata.bind'] = @("https://graph.microsoft.com/v1.0/users/$ownerId") }
    Invoke-Step $e.Name 'Create group' { Invoke-LabGraph -Method POST -Uri 'v1.0/groups' -Body $body | Out-Null; $stats.GroupsCreated++ }
    $created = $true
}
if ($created -and -not $WhatIfPreference) { Start-Sleep -Seconds 5; $map = Get-LabGroupMap -Refresh }

if ($full -or $inScope.ContainsKey('P11')) {
    foreach ($e in $catalog) {
        $o = $ownerByTitle[$e.OwnerTitle]
        Sync-GroupOwners -Entry $e -OwnerIds @($o | Where-Object { $_ })
    }
}
#endregion

#region 3. Baseline access ----------------------------------------------------------------------
Write-Host 'Step 3/6  Baseline access (role-matrix groups, managers, no stray roles)' -ForegroundColor Cyan
$i = 0
foreach ($rec in $people) {
    $i++; Write-Progress -Activity 'Access' -Status $rec.DisplayName -PercentComplete (100 * $i / [math]::Max(1, $people.Count))
    if (-not $idByEmp.ContainsKey($rec.EmployeeId)) { continue }
    $uid = $idByEmp[$rec.EmployeeId]; $label = Get-PrimaryUpn $rec
    Sync-Groups -UserId $uid -Label $label -Expected (Get-BaselineGroups $rec)
    Sync-Roles  -UserId $uid -Label $label -Expected @()

    $wantMgr = if ($rec.ManagerEmployeeId) {
        if ($idByEmp.ContainsKey($rec.ManagerEmployeeId)) { $idByEmp[$rec.ManagerEmployeeId] } else { (Get-PrimaryAccount $rec.ManagerEmployeeId).id }
    } else { $null }
    $haveMgr = (Get-LabManager -UserId $uid)
    $haveMgrId = if ($haveMgr) { $haveMgr.id } else { $null }
    if ($wantMgr -and $wantMgr -ne $haveMgrId) {
        Invoke-Step $label 'Set manager' { Set-LabManager -UserId $uid -ManagerId $wantMgr }
    } elseif (-not $wantMgr -and $haveMgrId) {
        Invoke-Step $label 'Remove manager' { Remove-LabManager -UserId $uid }
    }
}
Write-Progress -Activity 'Access' -Completed
#endregion

#region 4. Clean up earlier ticket work --------------------------------------------------------
Write-Host 'Step 4/6  Clearing earlier ticket work' -ForegroundColor Cyan
foreach ($tid in 'T01', 'T02', 'T03') {
    if (-not $inScope.ContainsKey($tid)) { continue }
    $empId = $inScope[$tid].EmployeeId
    $hire = @($hr.Changes | Where-Object EmployeeId -eq $empId) | Select-Object -First 1
    $targets = @(Find-LabUserByEmployeeId -EmployeeId $empId)
    if ($hire) { $byUpn = Get-LabUser -Id (Get-PrimaryUpn $hire); if ($byUpn -and $targets.id -notcontains $byUpn.id) { $targets += $byUpn } }
    foreach ($u in $targets) {
        Invoke-Step $u.userPrincipalName "Delete new-hire account from earlier practice ($tid)" { Remove-LabUserPermanently -UserId $u.id; $stats.Removed++ }
    }
}
if ($inScope.ContainsKey('T14')) {
    $email = ($inScope['T14'].Value -replace '^Guest:', '' -split '\|')[0]
    foreach ($g in @(Get-LabVendorGuests | Where-Object { $_.mail -eq $email })) {
        Invoke-Step $email 'Delete vendor guest from earlier practice (T14)' { Remove-LabUserPermanently -UserId $g.id; $stats.Removed++ }
    }
}
#endregion

#region 5. Non-HR accounts (shared, service, vendor) -------------------------------------------
Write-Host 'Step 5/6  Shared, service and vendor accounts' -ForegroundColor Cyan
foreach ($s in $scope) {
    switch -Regex ($s.Value) {
        '^(SharedAccount|ServiceAccount):(.+)$' { Sync-SpecialAccount -Value $Matches[2] }
        '^VendorGuest:(.+)$'                    { Sync-VendorGuest -Value $Matches[1] }
    }
}
#endregion

#region 6. Plant the problems ------------------------------------------------------------------
Write-Host 'Step 6/6  Planting hidden problems and ticket setups' -ForegroundColor Cyan
foreach ($s in $scope) {
    $emps = @($s.EmployeeId -split ';' | Where-Object { $_ })
    switch -Regex ($s.Value) {
        '^EnableWithAccess$' {
            foreach ($e in $emps) {
                $u = Get-PrimaryAccount $e; if (-not $u) { continue }
                $rec = $feedById[$e]
                $asActive = [pscustomobject]@{ Department = $rec.Department; JobTitle = $rec.JobTitle; Location = $rec.Location; EmployeeType = $rec.EmployeeType; Status = 'Active'; EndDate = '' }
                Invoke-Step $u.userPrincipalName "$($s.ScenarioId): re-enable (missed termination)" {
                    Invoke-LabGraph -Method PATCH -Uri ('v1.0/users/{0}' -f $u.id) -Body @{ accountEnabled = $true } | Out-Null
                }
                foreach ($g in (Get-LabExpectedGroups -Record $asActive)) {
                    Invoke-Step $u.userPrincipalName "$($s.ScenarioId): keep $g" { Add-LabGroupMember -GroupName $g -UserId $u.id }
                }
                $stats.Planted++
            }
        }
        '^AddGroups:(.+)$' {
            $groups = $Matches[1] -split ';'
            foreach ($e in $emps) {
                $u = Get-PrimaryAccount $e; if (-not $u) { continue }
                foreach ($g in $groups) { Invoke-Step $u.userPrincipalName "$($s.ScenarioId): add $g" { Add-LabGroupMember -GroupName $g -UserId $u.id } }
                $stats.Planted++
            }
        }
        '^AssignRole:(.+)$' {
            $role = $Matches[1]
            foreach ($e in $emps) {
                $u = Get-PrimaryAccount $e; if (-not $u) { continue }
                Invoke-Step $u.userPrincipalName "$($s.ScenarioId): assign $role to everyday account" { Add-LabRoleAssignment -PrincipalId $u.id -RoleName $role }
                $stats.Planted++
            }
        }
        '^AdminAccount:(.+)$' {
            $role = $Matches[1]
            foreach ($e in $emps) {
                $a = Get-AdminAccount $e; if (-not $a) { continue }
                Invoke-Step $a.userPrincipalName "$($s.ScenarioId): leave admin account enabled with $role" {
                    Invoke-LabGraph -Method PATCH -Uri ('v1.0/users/{0}' -f $a.id) -Body @{ accountEnabled = $true } | Out-Null
                    Add-LabRoleAssignment -PrincipalId $a.id -RoleName $role
                }
                $stats.Planted++
            }
        }
        '^StaleOwner:(.+)$' {
            $name = $Matches[1]
            $former = Get-PrimaryAccount $emps[0]
            if ((Get-LabGroupMap)[$name] -and $former) {
                Invoke-Step $name "$($s.ScenarioId): make $($former.displayName) (former employee) the only owner" {
                    Add-LabGroupOwner -GroupName $name -UserId $former.id
                    foreach ($o in @(Get-LabGroupOwners -GroupName $name | Where-Object { $_.id -ne $former.id })) {
                        Remove-LabGroupOwner -GroupName $name -UserId $o.id | Out-Null
                    }
                }
                $stats.Planted++
            }
        }
        '^StaleTitle:(.+)$' {
            $title = $Matches[1]
            foreach ($e in $emps) {
                $u = Get-PrimaryAccount $e; if (-not $u) { continue }
                Invoke-Step $u.userPrincipalName "$($s.ScenarioId): set outdated title '$title'" {
                    Invoke-LabGraph -Method PATCH -Uri ('v1.0/users/{0}' -f $u.id) -Body @{ jobTitle = $title } | Out-Null
                }
                $stats.Planted++
            }
        }
        '^(SharedAccount|ServiceAccount|VendorGuest):' { $stats.Planted++ }
    }
}
#endregion

Write-Host ''
Write-Host ($(if ($WhatIfPreference) { 'Dry run finished - nothing was changed.' } else { 'Cedar Valley Health is ready.' })) -ForegroundColor Green
$stats.GetEnumerator() | ForEach-Object { Write-Host ('  {0,-15} {1}' -f $_.Key, $_.Value) }
Write-Host ''
Write-Host 'Your ticket queue: queue\README.md   |   Check progress: .\lab\03-Test-LabScenarios.ps1' -ForegroundColor Cyan
