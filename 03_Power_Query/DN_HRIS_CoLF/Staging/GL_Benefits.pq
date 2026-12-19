/*  
    NetSuite | GL_Benefits 
    Created by: Andrew Fields, FMVA®
    Purpose: Globalized Benefits Rates (US ONLY)
    
    Use Case: 
     + Solves US Benefits Rates 
     + When DEEL [Employer Cost USD] is unavailable
     + Burden Rate Back-Solve
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = MCIS_CoL,  //  <--- SOURCE CSV REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === Remove Bottom Row Total ===
    #"Remove Bottom Row Total" = Table.RemoveLastN(
    Source,
     1
    ),

    // === Remove Blank Top Rows ===
    #"Remove Blank Top Rows" = Table.Skip(
    #"Remove Bottom Row Total",
     5
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Remove Blank Top Rows",
    {
     "Column1",
     "Column2",
     "Column4"
    }
    ),

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    #"Drop Immaterial Columns", 
     [PromoteAllScalars=true]
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Promote Headers",
    {
     {"Acct. #", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 0 (GL_Benefits → CARL)
    // ==========================================================

    // === Nested Join 0 ===
    #"Nested Join 0" = Table.NestedJoin(
    #"Explicit Type Casting", 
     {"Acct. #"},               //  <--- PRIMARY JOIN KEY --- 
     CARL,                      //  <--- ANCILLARY TABLE REFERENCE ---
     {"Acct_No"},               //  <--- CARL JOIN KEY ---
     "CARL", 
     JoinKind.LeftOuter
    ),

    // === Table Expansion 0 ===
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0", 
     "CARL", 
     {"Census", "H1", "H2", "Burden_Flag"}, 
     {"Census", "H1", "H2", "Burden_Flag"}
    ),

    // ==========================================================
    // BENEFITS CALCULATION (GLOBAL)
    // ==========================================================    

    // === Benefits ===
    // FC / FO = the CARL Census codes for the benefit accounts
    Benefits = List.Sum(
    Table.SelectRows(
    #"Table Expansion 0",
     each 
     ([Census] = "FC" or [Census] = "FO") 
     and [Burden_Flag] = 1)
     [#"Sum of Amount"]
    ),

    // === Taxes ===
    Taxes = List.Sum(
    Table.SelectRows(
    #"Table Expansion 0",
     each 
     [Burden_Flag] = 0)
     [#"Sum of Amount"]
    ),

    // === Manufactured US Key + Ratio ===
    #"US Benefit Ratio" = #table(
     type table 
     [GEO_2 = text, Benefits = number, Taxes = number, Benefit_Tax_Ratio = number],
     {{ "US", Benefits, Taxes, Benefits / Taxes }}
    ),
    
    // === Drop Calculation Predecessors ===
    #"Drop Calculation Predecessors" = Table.RemoveColumns(
    #"US Benefit Ratio",
    {
     "Benefits", 
     "Taxes"
    }
    )

in
    #"Drop Calculation Predecessors"

//  [END OF BLOCK]