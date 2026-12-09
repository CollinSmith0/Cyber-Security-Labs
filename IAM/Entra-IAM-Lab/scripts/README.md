# My IAM tooling

This folder is for **my** PowerShell. It's what I use to work the tickets in `../queue`.

Plan (built up as I work through the queue):

| Script | Ticket types it handles | Status |
|---|---|---|
| `Connect-Lab.ps1` | Connect to Graph with least-privilege scopes | Not started |
| `Get-UserAccess.ps1` | Snapshot a user's groups, roles and manager (before/after evidence) | Not started |
| `New-Employee.ps1` | Joiners: REQ-1001 to REQ-1003 | Not started |
| `Set-EmployeeRole.ps1` | Movers: REQ-1004, REQ-1005 | Not started |
| `Remove-EmployeeAccess.ps1` | Leavers: REQ-1007, REQ-1008 | Not started |
| `Grant-GroupAccess.ps1` | Access requests with approval and SoD checks: REQ-1009 to REQ-1012 | Not started |
| `Export-AccessReview.ps1` | Access reviews: TASK-3001 | Not started |
| `Invoke-HRReconciliation.ps1` | Monthly audit: TASK-3002 | Not started |

Rules I follow:
- Read from HR data (`../data`) and the role matrix (`../config/role-matrix.psd1`). Don't hard-code people or groups.
- Every change script supports `-WhatIf`.
- Every change is logged with the ticket ID.
- These scripts don't depend on `../lab` (that's the lab's equipment, not mine).
