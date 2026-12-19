/*  
    DEEL | Statutory_Rates 
    Created by: Andrew Fields, FMVA®
    Purpose: Statutory burden rates by country
    Use: Employer Tax By Country 
*/

let

    // ==========================================================
    // SOURCE
    // ========================================================== 

     Source = EMP_DTL,  //  <--- STAGING QUERY REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================    

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    Source,
    {
     "Worker ID", 
     "Person Status", 
     "Contract Group Name", 
     "Worker Start Date", 
     "Worker Last Day of Work (UTC)", 
     "Legal Full Name", 
     "Legal Entity Name", 
     "Worker Type", 
     "Job Title", 
     "Department Level 1", 
     "Department Level 2", 
     "Department Level 3", 
     "Pay Scale", 
     "ISO", 
     "Pay Rate"
    }
    ),

    // === Rename Country Code ===
    #"Rename Country Code" = Table.RenameColumns(
    #"Drop Immaterial Columns",
    {
     {"Contract Country Code", "GEO"}  //  <--- RENAME TO GEO ---
    }
    ),

    // ==========================================================
    // PARTIAL PAYSLIP SAFEGUARDS (Employer Cost < Gross)
    // ==========================================================     

    // === Employer Cost Safeguard ===
    #"Employer Cost Safeguard" = Table.AddColumn(
    #"Rename Country Code",
    "Employer Cost",
     each
     if [ICPP] = 1 
     and [Payroll Event Type] <> null
     and [Payroll Event Type] <> "OFFCYCLE"
     then [Employer Cost USD]
     else 0,
     type number
    ),

    // === Gross Pay Safeguard ===
    #"Gross Pay Safeguard" = Table.AddColumn(
    #"Employer Cost Safeguard",
    "Gross Pay",
     each
     if [ICPP] = 1 
     and [Payroll Event Type] <> null
     and [Payroll Event Type] <> "OFFCYCLE"
     then [Gross Pay USD]
     else 0,
     type number
    ),

    // === Filter Out Zero Values ===
    #"Filter Out Zero Values" = Table.SelectRows(
    #"Gross Pay Safeguard", 
     each 
     [Employer Cost] > 0 and [Gross Pay] > 0
    ),
    
    // === Drop Predecessors ===
    #"Drop Predecessors" = Table.RemoveColumns(
    #"Filter Out Zero Values",
    {
     "Employer Cost USD", 
     "Gross Pay USD", 
     "Payroll Event Type", "ICPP"
    }
    ),
    
    // ==========================================================
    // GROUP BY
    // ========================================================== 

    // === Group By Country ===     
    #"Group By Country" = Table.Group(
    #"Drop Predecessors", 
     {"GEO"},             //  <--- GROUPING --- 
    {
     {"Employer Cost", each List.Sum([Employer Cost]), type number},  //  <--- SUM OPERATOR --- 
     {"Gross Pay", each List.Sum([Gross Pay]), type number}           //  <--- SUM OPERATOR ---
    }
    ),

    // ==========================================================
    // NESTED JOIN 0 (Statutory_Rates → GL_Benefits)
    // ==========================================================

    // === Nested Join 0 ===
    #"Nested Join 0" = Table.NestedJoin(
    #"Group By Country", 
     {"GEO"},                         //  <--- PRIMARY JOIN KEY ---
     GL_Benefits,                     //  <--- GL_BENEFITS TABLE --- 
     {"GEO_2"},                       //  <--- SECONDARY JOIN KEY ---
     "GL_Benefits", 
     JoinKind.LeftOuter
    ),
    
    // === Table Expansion 0 ===
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0",
     "GL_Benefits",
     {"Benefit_Tax_Ratio"},
     {"Benefit_Tax_Ratio"}
    ),

    // ==========================================================
    // TAX-ONLY MULTIPLIER (statutory; no GL benefit lift)
    // ==========================================================

    // === Tax Multiplier ===
    // EC/Gross = the raw statutory burden BEFORE the GL benefit lift.
    // Non-US: equals Multiplier (no lift). US: below the full Multiplier.
    // Used for payroll-paid freelancers (employer tax, no benefits).
    #"Tax Multiplier" = Table.AddColumn(
    #"Table Expansion 0",
    "Tax_Multiplier",
     each
     [Employer Cost] / [Gross Pay],   //  <--- US = PAYROLL TAX ONLY ---
     type number
    ),

    // ==========================================================
    // BURDEN RATE + MULTIPLIER CALCULATIONS
    // ==========================================================

    // === Burden % ===
    #"Burden Rate" = Table.AddColumn(
    #"Tax Multiplier",
    "Burden Rate",
     each 
     (([Employer Cost] - [Gross Pay]) / [Gross Pay]) * (1 + ([Benefit_Tax_Ratio] ?? 0)),
     Percentage.Type
    ),

    // === Multiplier ===
    #"Multiplier" = Table.AddColumn(
    #"Burden Rate", 
    "Multiplier",
    each 
    1 + [Burden Rate], type number
    ),
    
    // === Drop Calculation Predecessors ===
    #"Drop Calculation Predecessors" = Table.RemoveColumns(
    Multiplier,
    {
     "Employer Cost",        //  <--- EMP_DTL PREDECESSOR --- 
     "Gross Pay",            //  <--- EMP_DTL PREDECESSOR ---
     "Benefit_Tax_Ratio"     //  <--- CALCULATION PREDECESSOR ---
    }
    )

in
    #"Drop Calculation Predecessors"

//  [END OF BLOCK]