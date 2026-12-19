/*  
    GL | COL_ACTUALS
    Created by: Andrew Fields, FMVA®
    Purpose: PFY + CFY Actuals
    Use Case: Comparative Forecasting
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = MCIS_CoL,  //  <--- SOURCE CSV REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // === DROP BOTTOM ROW TOTAL ===
    #"DROP BOTTOM ROW TOTAL" = Table.RemoveLastN(
    Source,
     1
    ),

    // === DROP HEADER IMPAIRMENTS ===
    #"DROP HEADER IMPAIRMENTS" = Table.Skip(
    #"DROP BOTTOM ROW TOTAL",
     5
    ),

    // === DROP IMMATERIAL COLUMNS ===
    #"DROP IMMATERIAL COLUMNS" = Table.RemoveColumns(
    #"DROP HEADER IMPAIRMENTS",
     {"Column4"}
    ),

    // === PROMOTE HEADERS ===
    #"PROMOTE HEADERS" = Table.PromoteHeaders(
    #"DROP IMMATERIAL COLUMNS", 
     [PromoteAllScalars=true]
    ),

    // === EXPLICIT TYPE CASTING ===
    #"EXPLICIT TYPE CASTING" = Table.TransformColumnTypes(
    #"PROMOTE HEADERS",
    {
     {"Period", type date}, 
     {"Acct.", type text},    //  <--- MUST MATCH MCIS_CoL --- 
     {"Acct. #", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 0 (MCIS_CoL → CARL) 
    // ==========================================================

    // === NESTED JOIN 0 ===
    #"NESTED JOIN 0" = Table.NestedJoin(
    #"EXPLICIT TYPE CASTING", 
     {"Acct. #"},              //  <--- PRIMARY JOIN KEY --- 
     CARL,                     //  <--- GL MAPPING TABLE ---
     {"Acct_No"},              //  <--- SECONDARY JOIN KEY ---
     "CARL", 
     JoinKind.LeftOuter
    ),

    // === TABLE EXPANSION 0 ===
    #"TABLE EXPANSION 0" = Table.ExpandTableColumn(
    #"NESTED JOIN 0", 
    "CARL", 
     {"Census", "H1", "H2", "Burden_Flag"}, 
     {"Census", "H1", "H2", "Burden_Flag"}
    ),

    // === FLAG FILTERING (DROPS NULLS) ===
    #"FLAG FILTERING" = Table.SelectRows(
    #"TABLE EXPANSION 0", 
     each 
     ([Burden_Flag] <> null)    //  <--- DROPS NULL VALUES ---
    ),

    // === DROP BURDEN FLAG ===
    #"DROP BURDEN FLAG" = Table.RemoveColumns(
    #"FLAG FILTERING",
     {"Burden_Flag"}
    ),

    // ==========================================================
    // FINAL OUTPUT (LAYOUT)
    // ==========================================================

    // === NORMALIZE ACCT NAMES ===
    #"NORMALIZE ACCT NAMES" = Table.TransformColumns(
    #"DROP BURDEN FLAG", 
    {
    {
     "Acct.", 
     each Text.AfterDelimiter(_, ": "), 
     type text
    }
    }
    ),

    // === SORTING (PERIOD + IS ACCOUNT FLOW) ===
    #"SORTING" = Table.Sort(
    #"NORMALIZE ACCT NAMES",
    {
     {"Period", Order.Ascending}, 
     {"Acct. #", Order.Ascending}
    }
    ),

    // === FINAL COLUMN ORDERING ===
    #"FINAL COLUMN ORDERING" = Table.ReorderColumns(
    #"SORTING",
    {
     "Census", 
     "H1", 
     "H2", 
     "Acct. #", 
     "Acct.", 
     "Period", 
     "Sum of Amount"
    }
    )

in
    #"FINAL COLUMN ORDERING"

//  [END OF BLOCK]