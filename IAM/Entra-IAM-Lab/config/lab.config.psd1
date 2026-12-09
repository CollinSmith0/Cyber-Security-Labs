@{
    # Fictional organization. Every lab user gets this companyName; the lab scripts use it
    # (plus the group description tag) to find what they created.
    CompanyName   = 'Cedar Valley Health'
    LabTag        = 'CVHLAB'

    # Leave blank to use the tenant's default domain (xxxx.onmicrosoft.com).
    TenantDomain  = ''
    UsageLocation = 'US'

    # Same seed = same people, same tickets, same hidden problems.
    # Change it to get different people with the same scenario types.
    RandomSeed    = 2026

    # First location is HQ. Departments listed in AdminDepartments always sit at HQ.
    Locations        = @('Main Campus', 'Northside Clinic', 'Riverbend Clinic')
    AdminDepartments = @('Executive', 'Health Information Management', 'Revenue Cycle', 'Compliance & Privacy', 'HR', 'IT')

    # Email domain used for fictional vendor guests (must stay a .example domain).
    VendorDomain  = 'carechart-vendor.example'

    # Delegated Graph permissions the LAB scripts need (seed, checker, teardown).
    LabGraphScopes = @(
        'User.ReadWrite.All'
        'Group.ReadWrite.All'
        'Directory.ReadWrite.All'
        'RoleManagement.ReadWrite.Directory'
        'User.Invite.All'
        # Needed to enable/disable or rename accounts that hold admin roles (adm- accounts).
        # Entra protects privileged users; User.ReadWrite.All alone is refused.
        'Directory.AccessAsUser.All'
    )

    # Job titles that get a separate privileged account (adm-first.last) with a standing Entra role.
    AdminAccounts = @{
        'IAM Analyst'           = 'User Administrator'
        'Service Desk Manager'  = 'Helpdesk Administrator'
        'Systems Administrator' = 'Cloud Application Administrator'
    }

    # Org chart. Head reports to the title in ReportsTo; managers report to the head;
    # staff report to a manager (or the head if the department has no managers).
    OrgChart = @(
        @{ Department = 'Executive';                     Head = 'Chief Executive Officer';      ReportsTo = '';                        Managers = @{};                          Staff = @{ 'Executive Assistant' = 1 } }
        @{ Department = 'Medical Staff';                 Head = 'Chief Medical Officer';        ReportsTo = 'Chief Executive Officer'; Managers = @{};                          Staff = @{ 'Physician' = 4; 'Nurse Practitioner' = 2; 'Physician Assistant' = 1 } }
        @{ Department = 'Nursing';                       Head = 'Director of Nursing';          ReportsTo = 'Chief Medical Officer';   Managers = @{ 'Charge Nurse' = 2 };      Staff = @{ 'Registered Nurse' = 6; 'Medical Assistant' = 3 } }
        @{ Department = 'Pharmacy';                      Head = 'Pharmacy Manager';             ReportsTo = 'Chief Medical Officer';   Managers = @{};                          Staff = @{ 'Pharmacist' = 2; 'Pharmacy Technician' = 2 } }
        @{ Department = 'Laboratory';                    Head = 'Lab Manager';                  ReportsTo = 'Chief Medical Officer';   Managers = @{};                          Staff = @{ 'Medical Lab Scientist' = 2; 'Phlebotomist' = 2 } }
        @{ Department = 'Patient Access';                Head = 'Patient Access Manager';       ReportsTo = 'Chief Executive Officer'; Managers = @{};                          Staff = @{ 'Front Desk Representative' = 4; 'Scheduler' = 2; 'Referral Coordinator' = 1 } }
        @{ Department = 'Health Information Management'; Head = 'HIM Manager';                  ReportsTo = 'Chief Executive Officer'; Managers = @{};                          Staff = @{ 'Medical Records Specialist' = 2; 'Release of Information Specialist' = 1 } }
        @{ Department = 'Revenue Cycle';                 Head = 'Revenue Cycle Director';       ReportsTo = 'Chief Executive Officer'; Managers = @{ 'Billing Supervisor' = 1 }; Staff = @{ 'Medical Coder' = 2; 'Billing Specialist' = 2 } }
        @{ Department = 'Compliance & Privacy';          Head = 'Compliance & Privacy Officer'; ReportsTo = 'Chief Executive Officer'; Managers = @{};                          Staff = @{ 'Privacy Analyst' = 1 } }
        @{ Department = 'HR';                            Head = 'HR Director';                  ReportsTo = 'Chief Executive Officer'; Managers = @{};                          Staff = @{ 'HR Generalist' = 1; 'Payroll Specialist' = 2 } }
        @{ Department = 'IT';                            Head = 'IT Director';                  ReportsTo = 'Chief Executive Officer'; Managers = @{ 'Service Desk Manager' = 1 }; Staff = @{ 'Service Desk Analyst' = 2; 'Systems Administrator' = 2; 'EHR Analyst' = 1; 'IAM Analyst' = 1 } }
    )
}
