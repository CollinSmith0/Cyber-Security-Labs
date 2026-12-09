<#
.SYNOPSIS
    Plumbing for the Cedar Valley Health LAB scripts (generator, seed, checker, teardown).

.DESCRIPTION
    This module is lab equipment, not the analyst's tooling. Your own IAM scripts
    (onboarding, offboarding, access requests...) live in ../scripts and should not
    depend on this module.

    Graph calls go through Invoke-MgGraphRequest (Microsoft.Graph.Authentication only),
    so the lab works regardless of which Graph SDK sub-modules are installed.
#>

# Module functions don't inherit the calling script's $ErrorActionPreference, so set it here:
# any failed Graph call must stop the script instead of carrying on with bad data.
$ErrorActionPreference = 'Stop'

$script:LabRoot      = Split-Path -Parent $PSScriptRoot
$script:Config       = $null
$script:Matrix       = $null
$script:TenantDomain = $null
$script:GroupCache   = $null
$script:RoleDefCache = @{}
$script:UserSelect   = 'id,displayName,givenName,surname,userPrincipalName,mail,accountEnabled,department,jobTitle,employeeId,employeeType,companyName,officeLocation,usageLocation,userType,createdDateTime'

#region Config and paths -------------------------------------------------------

function Get-LabPath {
    param([ValidateSet('Root', 'Config', 'Data', 'Queue', 'Docs')][string]$Name = 'Root')
    switch ($Name) {
        'Root'   { $script:LabRoot }
        'Config' { Join-Path $script:LabRoot 'config' }
        'Data'   { Join-Path $script:LabRoot 'data' }
        'Queue'  { Join-Path $script:LabRoot 'queue' }
        'Docs'   { Join-Path $script:LabRoot 'docs' }
    }
}

function Get-LabConfig {
    if (-not $script:Config) {
        $script:Config = Import-PowerShellDataFile -Path (Join-Path (Get-LabPath Config) 'lab.config.psd1')
    }
    $script:Config
}

function Get-LabRoleMatrix {
    if (-not $script:Matrix) {
        $script:Matrix = Import-PowerShellDataFile -Path (Join-Path (Get-LabPath Config) 'role-matrix.psd1')
    }
    $script:Matrix
}

function Get-LabHRData {
    <# Returns @{ Feed = <current HR records>; Changes = <pending HR changes>; Scenarios = <scenario targets>; Meta = <generation info> } #>
    $data = Get-LabPath Data
    $feedPath = Join-Path $data 'hr_feed.csv'
    if (-not (Test-Path $feedPath)) {
        throw "No HR data found. Run lab\01-New-LabData.ps1 first."
    }
    @{
        Feed      = @(Import-Csv $feedPath)
        Changes   = @(Import-Csv (Join-Path $data 'hr_changes.csv'))
        Scenarios = @(Import-Csv (Join-Path $data 'scenarios.csv'))
        Meta      = Get-Content (Join-Path $data 'generated.json') -Raw | ConvertFrom-Json
    }
}

#endregion

#region Pure helpers (no Graph) --------------------------------------------------

function ConvertTo-LabUpnPrefix {
    <# 'José','O''Brien' -> 'jose.obrien' #>
    param([Parameter(Mandatory)][string]$FirstName, [Parameter(Mandatory)][string]$LastName)
    $clean = {
        param([string]$Text)
        $decomposed = $Text.Normalize([Text.NormalizationForm]::FormD)
        $sb = [Text.StringBuilder]::new()
        foreach ($c in $decomposed.ToCharArray()) {
            if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
                [void]$sb.Append($c)
            }
        }
        ($sb.ToString() -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
    }
    '{0}.{1}' -f (& $clean $FirstName), (& $clean $LastName)
}

function New-LabPassword {
    param([int]$Length = 20)
    $sets = @('ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!@#%*-_=+?')
    $all = -join $sets
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $pick = {
        param([string]$From)
        $bytes = [byte[]]::new(4)
        $rng.GetBytes($bytes)
        $From[[BitConverter]::ToUInt32($bytes, 0) % $From.Length]
    }
    $chars = [System.Collections.Generic.List[char]]::new()
    foreach ($s in $sets) { $chars.Add((& $pick $s)) }
    while ($chars.Count -lt $Length) { $chars.Add((& $pick $all)) }
    -join ($chars | Sort-Object { $b = [byte[]]::new(4); $rng.GetBytes($b); [BitConverter]::ToUInt32($b, 0) })
}

function Get-LabExpectedGroups {
    <#
    .SYNOPSIS  Groups a person should hold according to the role matrix (birthright + location + department + title).
    .PARAMETER Record  Object with Department, JobTitle, Location, EmployeeType, Status, EndDate.
    .PARAMETER AsOf    Date used to decide whether an EndDate has passed.
    #>
    param([Parameter(Mandatory)]$Record, [datetime]$AsOf = (Get-Date).Date)
    $m = Get-LabRoleMatrix
    $set = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    if ($Record.Status -eq 'Terminated') { return @() }
    if ($Record.EndDate -and ([datetime]$Record.EndDate) -lt $AsOf) { return @() }

    $type = if ($Record.EmployeeType) { $Record.EmployeeType } else { 'Employee' }
    if ($m.WorkerTypes.ContainsKey($type)) { foreach ($g in $m.WorkerTypes[$type]) { [void]$set.Add($g) } }
    if ($Record.Location -and $m.Locations.ContainsKey($Record.Location)) { [void]$set.Add($m.Locations[$Record.Location]) }
    if ($Record.Department -and $m.Departments.ContainsKey($Record.Department)) {
        $d = $m.Departments[$Record.Department]
        [void]$set.Add($d.Group)
        foreach ($g in $d.Common) { [void]$set.Add($g) }
        if ($Record.JobTitle -and $d.Titles.ContainsKey($Record.JobTitle)) {
            foreach ($g in $d.Titles[$Record.JobTitle]) { [void]$set.Add($g) }
        }
    }
    @($set)
}

function Get-LabGroupCatalog {
    <# Every group the lab manages, with kind, owner title and description. #>
    $m = Get-LabRoleMatrix
    $entries = [ordered]@{}
    $add = {
        param($Name, $Kind, $OwnerTitle, $Description)
        if (-not $entries.Contains($Name)) {
            $entries[$Name] = [pscustomobject]@{ Name = $Name; Kind = $Kind; OwnerTitle = $OwnerTitle; Description = $Description }
        }
    }
    foreach ($r in $m.Requestable) { & $add $r.Name 'Requestable' $r.OwnerTitle $r.Description }

    $headOf = @{}
    foreach ($unit in (Get-LabConfig).OrgChart) { $headOf[$unit.Department] = $unit.Head }

    foreach ($type in ($m.WorkerTypes.Keys | Sort-Object)) {
        foreach ($g in $m.WorkerTypes[$type]) { & $add $g 'Birthright' $null "All $($type.ToLower())s" }
    }
    foreach ($loc in ($m.Locations.Keys | Sort-Object)) { & $add $m.Locations[$loc] 'Location' $null "Staff based at $loc" }
    foreach ($dept in ($m.Departments.Keys | Sort-Object)) {
        $d = $m.Departments[$dept]
        & $add $d.Group 'Department' $headOf[$dept] "$dept department"
        foreach ($g in $d.Common) { & $add $g (Get-LabGroupKind $g) $headOf[$dept] "Role access for $dept" }
        foreach ($t in ($d.Titles.Keys | Sort-Object)) {
            foreach ($g in $d.Titles[$t]) { & $add $g (Get-LabGroupKind $g) $headOf[$dept] "Role access ($dept)" }
        }
    }
    foreach ($e in $entries.Values) {
        if ($m.GroupOwners.ContainsKey($e.Name)) { $e.OwnerTitle = $m.GroupOwners[$e.Name] }
        if (-not $e.OwnerTitle) { $e.OwnerTitle = 'IT Director' }
    }
    $entries.Values | Sort-Object Name
}

function Get-LabGroupKind {
    param([string]$Name)
    switch -Wildcard ($Name) {
        'SG-ALL-*'   { 'Birthright' }
        'SG-LOC-*'   { 'Location' }
        'SG-DEPT-*'  { 'Department' }
        'SG-APP-*'   { 'Application' }
        'SG-ROLE-*'  { 'Role' }
        'SG-PHI-*'   { 'PatientData' }
        'SG-SHARE-*' { 'Share' }
        default      { 'Other' }
    }
}

function Test-LabSoD {
    <# Returns one object per SoD rule broken by the given set of group names. #>
    param([string[]]$GroupNames)
    foreach ($rule in (Get-LabRoleMatrix).SoDRules) {
        $hit = @($rule.Groups | Where-Object { $GroupNames -contains $_ })
        if ($hit.Count -ge 2) { [pscustomobject]@{ Rule = $rule.Name; Groups = ($hit -join ' + ') } }
    }
}

#endregion

#region Graph plumbing ---------------------------------------------------------

function Connect-Lab {
    <# Connects with the scopes the lab scripts need (skips if already connected with them). #>
    param([switch]$Force)
    if (-not (Get-Module -ListAvailable Microsoft.Graph.Authentication)) {
        throw 'Microsoft.Graph.Authentication is not installed. Run: Install-Module Microsoft.Graph -Scope CurrentUser'
    }
    $scopes = (Get-LabConfig).LabGraphScopes
    $ctx = Get-MgContext
    $missing = if ($ctx) { @($scopes | Where-Object { $ctx.Scopes -notcontains $_ }) } else { $scopes }
    if ($Force -or -not $ctx -or $missing.Count) {
        Connect-MgGraph -Scopes $scopes -NoWelcome
        $ctx = Get-MgContext
    }
    Write-Host ("Connected as {0} (tenant {1})" -f $ctx.Account, $ctx.TenantId) -ForegroundColor DarkGray
}

function Invoke-LabGraph {
    <#
    .SYNOPSIS  Thin wrapper around Invoke-MgGraphRequest: JSON body, advanced-query header, paging, PSObject output.
    #>
    param(
        [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string]$Method = 'GET',
        [Parameter(Mandatory)][string]$Uri,
        $Body,
        [switch]$Eventual,
        [switch]$All
    )
    $params = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject'; ErrorAction = 'Stop' }
    if ($Eventual) { $params.Headers = @{ ConsistencyLevel = 'eventual' } }
    if ($null -ne $Body) {
        $params.Body = ($Body | ConvertTo-Json -Depth 10 -Compress)
        $params.ContentType = 'application/json'
    }
    if (-not $All) {
        try { return (Invoke-MgGraphRequest @params) } catch { throw }
    }

    $results = [System.Collections.Generic.List[object]]::new()
    $next = $Uri
    while ($next) {
        $params.Uri = $next
        try { $page = Invoke-MgGraphRequest @params } catch { throw }
        if ($null -eq $page) { break }
        foreach ($item in @($page.value)) { if ($null -ne $item) { $results.Add($item) } }
        $next = if ($page.PSObject.Properties['@odata.nextLink']) { $page.'@odata.nextLink' } else { $null }
    }
    $results.ToArray()
}

function Test-LabNotFound {
    param($ErrorRecord)
    "$($ErrorRecord.Exception.Message) $($ErrorRecord.ErrorDetails)" -match '404 Not Found|Request_ResourceNotFound|ResourceNotFound|\bNotFound\b|does not exist'
}

function Invoke-LabRetry {
    <# Retries a script block while a freshly created object has not replicated yet. #>
    param([Parameter(Mandatory)][scriptblock]$ScriptBlock, [int]$Attempts = 6)
    for ($i = 1; $i -le $Attempts; $i++) {
        try { return & $ScriptBlock }
        catch {
            if ($i -eq $Attempts -or -not (Test-LabNotFound $_)) { throw }
            Start-Sleep -Seconds (2 * $i)
        }
    }
}

function Get-LabTenantDomain {
    if ($script:TenantDomain) { return $script:TenantDomain }
    $cfg = Get-LabConfig
    if ($cfg.TenantDomain) { $script:TenantDomain = $cfg.TenantDomain; return $script:TenantDomain }
    $org = Invoke-LabGraph -Uri 'v1.0/organization?$select=verifiedDomains'
    $script:TenantDomain = @($org.value[0].verifiedDomains | Where-Object { $_.isDefault })[0].name
    $script:TenantDomain
}

function Get-LabUser {
    <# By object id or UPN. Returns $null when it does not exist. #>
    param([Parameter(Mandatory)][string]$Id)
    try { Invoke-LabGraph -Uri ('v1.0/users/{0}?$select={1}' -f [uri]::EscapeDataString($Id), $script:UserSelect) }
    catch { if (Test-LabNotFound $_) { $null } else { throw } }
}

function Find-LabUserByEmployeeId {
    <# All accounts carrying this employeeId (primary + adm- account). #>
    param([Parameter(Mandatory)][string]$EmployeeId)
    @(Invoke-LabGraph -Uri ('v1.0/users?$filter=employeeId eq ''{0}''&$count=true&$select={1}' -f $EmployeeId, $script:UserSelect) -Eventual -All)
}

function Get-LabLabUsers {
    <# Every member account stamped with the lab companyName. #>
    $company = (Get-LabConfig).CompanyName
    @(Invoke-LabGraph -Uri ('v1.0/users?$filter=companyName eq ''{0}''&$count=true&$select={1}&$top=999' -f $company, $script:UserSelect) -Eventual -All)
}

function Get-LabVendorGuests {
    $domain = (Get-LabConfig).VendorDomain
    @(Invoke-LabGraph -Uri ('v1.0/users?$filter=userType eq ''Guest''&$count=true&$select={0}&$top=999' -f $script:UserSelect) -Eventual -All |
        Where-Object { $_.mail -like "*@$domain" })
}

function Get-LabGroupMap {
    <# displayName -> group object, for all SG- groups. Cached; use -Refresh after creating groups. #>
    param([switch]$Refresh)
    if ($Refresh -or -not $script:GroupCache) {
        $script:GroupCache = @{}
        $groups = Invoke-LabGraph -Uri 'v1.0/groups?$filter=startswith(displayName,''SG-'')&$select=id,displayName,description&$top=999' -All
        foreach ($g in $groups) { $script:GroupCache[$g.displayName] = $g }
    }
    $script:GroupCache
}

function Get-LabUserGroups {
    <# Names of SG- groups the user is a direct member of. #>
    param([Parameter(Mandatory)][string]$UserId)
    $items = Invoke-LabGraph -Uri ('v1.0/users/{0}/memberOf?$select=id,displayName&$top=999' -f $UserId) -All
    @($items | Where-Object { $_.'@odata.type' -eq '#microsoft.graph.group' -and $_.displayName -like 'SG-*' } |
        ForEach-Object displayName | Sort-Object)
}

function Add-LabGroupMember {
    param([Parameter(Mandatory)][string]$GroupName, [Parameter(Mandatory)][string]$UserId)
    $g = (Get-LabGroupMap)[$GroupName]
    if (-not $g) { throw "Group '$GroupName' does not exist in the tenant." }
    try {
        Invoke-LabRetry {
            Invoke-LabGraph -Method POST -Uri ('v1.0/groups/{0}/members/$ref' -f $g.id) -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$UserId" } | Out-Null
        }
    }
    catch { if ("$($_.Exception.Message) $($_.ErrorDetails)" -notmatch 'already exist') { throw } }
}

function Remove-LabGroupMember {
    param([Parameter(Mandatory)][string]$GroupName, [Parameter(Mandatory)][string]$UserId)
    $g = (Get-LabGroupMap)[$GroupName]
    if (-not $g) { return }
    try { Invoke-LabGraph -Method DELETE -Uri ('v1.0/groups/{0}/members/{1}/$ref' -f $g.id, $UserId) | Out-Null }
    catch { if (-not (Test-LabNotFound $_)) { throw } }
}

function Get-LabGroupOwners {
    param([Parameter(Mandatory)][string]$GroupName)
    $g = (Get-LabGroupMap)[$GroupName]
    if (-not $g) { return @() }
    @(Invoke-LabGraph -Uri ('v1.0/groups/{0}/owners?$select=id,displayName,userPrincipalName,jobTitle' -f $g.id) -All)
}

function Add-LabGroupOwner {
    param([Parameter(Mandatory)][string]$GroupName, [Parameter(Mandatory)][string]$UserId)
    $g = (Get-LabGroupMap)[$GroupName]
    if (-not $g) { throw "Group '$GroupName' does not exist in the tenant." }
    try {
        Invoke-LabRetry {
            Invoke-LabGraph -Method POST -Uri ('v1.0/groups/{0}/owners/$ref' -f $g.id) -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$UserId" } | Out-Null
        }
    }
    catch { if ("$($_.Exception.Message) $($_.ErrorDetails)" -notmatch 'already exist') { throw } }
}

function Remove-LabGroupOwner {
    <# Returns $false (with a warning) if Entra refuses because it is the group's last owner. #>
    param([Parameter(Mandatory)][string]$GroupName, [Parameter(Mandatory)][string]$UserId)
    $g = (Get-LabGroupMap)[$GroupName]
    if (-not $g) { return $false }
    try { Invoke-LabGraph -Method DELETE -Uri ('v1.0/groups/{0}/owners/{1}/$ref' -f $g.id, $UserId) | Out-Null; $true }
    catch {
        $msg = "$($_.Exception.Message) $($_.ErrorDetails)"
        if ($msg -match 'at least one owner') { Write-Warning "$GroupName must keep at least one owner; left $UserId in place."; return $false }
        if (Test-LabNotFound $_) { return $true }
        throw
    }
}

function Get-LabManager {
    param([Parameter(Mandatory)][string]$UserId)
    try { Invoke-LabGraph -Uri ('v1.0/users/{0}/manager?$select=id,displayName,employeeId' -f $UserId) }
    catch { if (Test-LabNotFound $_) { $null } else { throw } }
}

function Set-LabManager {
    param([Parameter(Mandatory)][string]$UserId, [Parameter(Mandatory)][string]$ManagerId)
    Invoke-LabRetry {
        Invoke-LabGraph -Method PUT -Uri ('v1.0/users/{0}/manager/$ref' -f $UserId) -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$ManagerId" } | Out-Null
    }
}

function Remove-LabManager {
    param([Parameter(Mandatory)][string]$UserId)
    try { Invoke-LabGraph -Method DELETE -Uri ('v1.0/users/{0}/manager/$ref' -f $UserId) | Out-Null }
    catch { if (-not (Test-LabNotFound $_)) { throw } }
}

function Get-LabRoleDefinitionId {
    param([Parameter(Mandatory)][string]$RoleName)
    if (-not $script:RoleDefCache.ContainsKey($RoleName)) {
        $r = Invoke-LabGraph -Uri ('v1.0/roleManagement/directory/roleDefinitions?$filter=displayName eq ''{0}''&$select=id,displayName' -f $RoleName)
        if (-not @($r.value).Count) { throw "Entra role '$RoleName' not found." }
        $script:RoleDefCache[$RoleName] = $r.value[0].id
    }
    $script:RoleDefCache[$RoleName]
}

function Get-LabRoleAssignments {
    <# Directory role assignments held by a principal: objects with Id and Role (display name). #>
    param([Parameter(Mandatory)][string]$PrincipalId)
    $items = Invoke-LabGraph -Uri ('v1.0/roleManagement/directory/roleAssignments?$filter=principalId eq ''{0}''&$expand=roleDefinition' -f $PrincipalId) -All
    foreach ($a in $items) { [pscustomobject]@{ Id = $a.id; Role = $a.roleDefinition.displayName } }
}

function Add-LabRoleAssignment {
    param([Parameter(Mandatory)][string]$PrincipalId, [Parameter(Mandatory)][string]$RoleName)
    if (@(Get-LabRoleAssignments -PrincipalId $PrincipalId | Where-Object Role -eq $RoleName).Count) { return }
    $body = @{
        '@odata.type'    = '#microsoft.graph.unifiedRoleAssignment'
        principalId      = $PrincipalId
        roleDefinitionId = (Get-LabRoleDefinitionId $RoleName)
        directoryScopeId = '/'
    }
    Invoke-LabRetry { Invoke-LabGraph -Method POST -Uri 'v1.0/roleManagement/directory/roleAssignments' -Body $body | Out-Null }
}

function Remove-LabRoleAssignment {
    param([Parameter(Mandatory)][string]$PrincipalId, [Parameter(Mandatory)][string]$RoleName)
    foreach ($a in @(Get-LabRoleAssignments -PrincipalId $PrincipalId | Where-Object Role -eq $RoleName)) {
        Invoke-LabGraph -Method DELETE -Uri ('v1.0/roleManagement/directory/roleAssignments/{0}' -f $a.Id) | Out-Null
    }
}

function Remove-LabUserPermanently {
    <# Deletes a user and purges it from the recycle bin so the UPN can be reused on the next reset. #>
    param([Parameter(Mandatory)][string]$UserId)
    try { Invoke-LabGraph -Method DELETE -Uri ('v1.0/users/{0}' -f $UserId) | Out-Null }
    catch { if (-not (Test-LabNotFound $_)) { throw } }
    try { Invoke-LabRetry { Invoke-LabGraph -Method DELETE -Uri ('v1.0/directory/deletedItems/{0}' -f $UserId) | Out-Null } }
    catch { if (-not (Test-LabNotFound $_)) { Write-Warning "Could not purge $UserId from deleted items: $($_.Exception.Message)" } }
}

#endregion

Export-ModuleMember -Function *-Lab*
