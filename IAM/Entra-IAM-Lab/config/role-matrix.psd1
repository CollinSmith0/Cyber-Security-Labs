@{
    # ---------------------------------------------------------------------------
    # Cedar Valley Health - RBAC role matrix (the access rules)
    #
    # Automatic access = WorkerType + Location + Department groups + Title groups.
    # Requestable groups are never automatic: they need manager AND owner approval.
    # Security groups stand in for application roles (there is no real EHR).
    # ---------------------------------------------------------------------------

    WorkerTypes = @{
        Employee   = @('SG-ALL-Employees')
        Contractor = @('SG-ALL-Contractors')
        Student    = @('SG-ALL-Students')
    }

    Locations = @{
        'Main Campus'      = 'SG-LOC-MainCampus'
        'Northside Clinic' = 'SG-LOC-Northside'
        'Riverbend Clinic' = 'SG-LOC-Riverbend'
    }

    Departments = @{
        'Executive' = @{
            Group  = 'SG-DEPT-Executive'
            Common = @('SG-SHARE-Executive-Board')
            Titles = @{}
        }
        'Medical Staff' = @{
            Group  = 'SG-DEPT-MedicalStaff'
            Common = @('SG-PHI-ClinicalNotes')
            Titles = @{
                'Chief Medical Officer' = @('SG-APP-EHR-Provider', 'SG-SHARE-Executive-Board')
                'Physician'             = @('SG-APP-EHR-Provider')
                'Nurse Practitioner'    = @('SG-APP-EHR-Provider')
                'Physician Assistant'   = @('SG-APP-EHR-Provider')
                'Medical Student'       = @('SG-APP-EHR-Student')
            }
        }
        'Nursing' = @{
            Group  = 'SG-DEPT-Nursing'
            Common = @('SG-PHI-ClinicalNotes')
            Titles = @{
                'Director of Nursing' = @('SG-APP-EHR-Nursing', 'SG-ROLE-NUR-StaffScheduling')
                'Charge Nurse'        = @('SG-APP-EHR-Nursing', 'SG-ROLE-NUR-StaffScheduling')
                'Registered Nurse'    = @('SG-APP-EHR-Nursing')
                'Medical Assistant'   = @('SG-APP-EHR-ClinicalSupport')
            }
        }
        'Pharmacy' = @{
            Group  = 'SG-DEPT-Pharmacy'
            Common = @('SG-APP-Pharmacy', 'SG-PHI-ClinicalNotes')
            Titles = @{
                'Pharmacy Manager'    = @('SG-ROLE-RX-Verify')
                'Pharmacist'          = @('SG-ROLE-RX-Verify')
                'Pharmacy Technician' = @('SG-ROLE-RX-OrderEntry')
            }
        }
        'Laboratory' = @{
            Group  = 'SG-DEPT-Laboratory'
            Common = @('SG-APP-LIS-User')
            Titles = @{
                'Lab Manager'           = @('SG-ROLE-LAB-ResultRelease')
                'Medical Lab Scientist' = @('SG-ROLE-LAB-ResultRelease')
            }
        }
        'Patient Access' = @{
            Group  = 'SG-DEPT-PatientAccess'
            Common = @('SG-APP-EHR-FrontDesk')
            Titles = @{
                'Referral Coordinator' = @('SG-APP-EHR-Referrals')
            }
        }
        'Health Information Management' = @{
            Group  = 'SG-DEPT-HIM'
            Common = @('SG-APP-EHR-HIM', 'SG-PHI-ClinicalNotes')
            Titles = @{
                'Release of Information Specialist' = @('SG-ROLE-HIM-ReleaseOfInfo')
            }
        }
        'Revenue Cycle' = @{
            Group  = 'SG-DEPT-RevenueCycle'
            Common = @('SG-APP-EHR-Billing')
            Titles = @{
                'Revenue Cycle Director' = @('SG-ROLE-BILL-ClaimsApprove')
                'Billing Supervisor'     = @('SG-ROLE-BILL-ClaimsApprove')
                'Medical Coder'          = @('SG-ROLE-BILL-ClaimsEntry')
                'Billing Specialist'     = @('SG-ROLE-BILL-ClaimsEntry')
            }
        }
        'Compliance & Privacy' = @{
            Group  = 'SG-DEPT-Compliance'
            Common = @('SG-APP-EHR-Audit')
            Titles = @{}
        }
        'HR' = @{
            Group  = 'SG-DEPT-HR'
            Common = @('SG-APP-HRIS-User')
            Titles = @{
                'HR Director'        = @('SG-ROLE-HR-Records', 'SG-ROLE-HR-PayrollApprove')
                'HR Generalist'      = @('SG-ROLE-HR-Records')
                'Payroll Specialist' = @('SG-ROLE-HR-Payroll')
            }
        }
        'IT' = @{
            Group  = 'SG-DEPT-IT'
            Common = @('SG-APP-ITSM-Agent')
            Titles = @{
                'Service Desk Manager'  = @('SG-ROLE-IT-ServiceDesk')
                'Service Desk Analyst'  = @('SG-ROLE-IT-ServiceDesk')
                'Systems Administrator' = @('SG-ROLE-IT-SysAdmin')
                'EHR Analyst'           = @('SG-APP-EHR-Admin')
                'IAM Analyst'           = @('SG-ROLE-IT-IAM')
            }
        }
    }

    # Never automatic (except SG-APP-EHR-Admin for the EHR Analyst title above).
    Requestable = @(
        @{ Name = 'SG-PHI-RestrictedRecords';    OwnerTitle = 'Compliance & Privacy Officer'; Description = 'Behavioral health and VIP patient records' }
        @{ Name = 'SG-EHR-BreakGlass';           OwnerTitle = 'Compliance & Privacy Officer'; Description = 'Emergency access to restricted records; every use is reviewed' }
        @{ Name = 'SG-APP-EHR-Admin';            OwnerTitle = 'IT Director';                  Description = 'EHR configuration and administration' }
        @{ Name = 'SG-APP-BI-Reports';           OwnerTitle = 'Revenue Cycle Director';       Description = 'Financial and operational reporting' }
        @{ Name = 'SG-EXT-EHR-Vendor-Support';   OwnerTitle = 'IT Director';                  Description = 'Time-limited access for EHR vendor engineers' }
    )

    # Owners for groups shared across departments. Everything else: requestable owner,
    # otherwise the head of the department the group belongs to.
    GroupOwners = @{
        'SG-ALL-Employees'         = 'HR Director'
        'SG-ALL-Contractors'       = 'HR Director'
        'SG-ALL-Students'          = 'Chief Medical Officer'
        'SG-LOC-MainCampus'        = 'Chief Executive Officer'
        'SG-LOC-Northside'         = 'Chief Executive Officer'
        'SG-LOC-Riverbend'         = 'Chief Executive Officer'
        'SG-PHI-ClinicalNotes'     = 'Chief Medical Officer'
        'SG-SHARE-Executive-Board' = 'Chief Executive Officer'
    }

    # Separation of duties: nobody may hold two groups from the same rule.
    SoDRules = @(
        @{ Name = 'Pharmacy: order entry vs verification'; Groups = @('SG-ROLE-RX-OrderEntry', 'SG-ROLE-RX-Verify') }
        @{ Name = 'Billing: claims entry vs approval';      Groups = @('SG-ROLE-BILL-ClaimsEntry', 'SG-ROLE-BILL-ClaimsApprove') }
        @{ Name = 'Payroll: processing vs approval';        Groups = @('SG-ROLE-HR-Payroll', 'SG-ROLE-HR-PayrollApprove') }
        @{ Name = 'EHR: administration vs access audit';    Groups = @('SG-APP-EHR-Admin', 'SG-APP-EHR-Audit') }
    )
}
