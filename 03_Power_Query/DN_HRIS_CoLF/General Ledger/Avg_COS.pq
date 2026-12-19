/*  
    GL | AVG_IC_COS (By Month)
    Created by: Andrew Fields, FMVA®
    Purpose: Average IC COS & Monthly Deltas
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
     1      //  <--- BOTTOM ROW TOTAL ---
    ),

    // === DROP HEADER IMPAIRMENTS ===
    #"DROP HEADER IMPAIRMENTS" = Table.Skip(
    #"DROP BOTTOM ROW TOTAL",
     5      //  <--- NETSUITE HEADERS --- 
    ),

    // === DROP IMMATERIAL COLS ===
    #"DROP IMMATERIAL COLS" = Table.RemoveColumns(
    #"DROP HEADER IMPAIRMENTS",
     {"Column4"}
    ),

    // === PROMOTE HEADERS ===
    #"PROMOTE HEADERS" = Table.PromoteHeaders(
    #"DROP IMMATERIAL COLS", 
     [PromoteAllScalars=true]
    ),

    // === EXPLICIT TYPE CASTING ===
    #"EXPLICIT TYPE CASTING" = Table.TransformColumnTypes(
    #"PROMOTE HEADERS",
    {
     {"Period", type date}, 
     {"Acct.", type text}, 
     {"Acct. #", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // === FILTER BY IC COS (53025) ===
    #"FILTER BY IC COS" = Table.SelectRows(
    #"EXPLICIT TYPE CASTING", 
    each 
     ([#"Acct. #"] = "53025")
    ),

    // === NORMALIZE GL ACCOUNT NAME ===
    #"NORMALIZE GL ACCOUNT NAME" = Table.TransformColumns(
    #"FILTER BY IC COS", 
    {
    {
    "Acct.", 
    each 
    Text.AfterDelimiter(_, ": "), 
    type text
    }
    }
    ),

    // === SORT PERIODS (OLDEST TO NEWEST) ===
    #"SORT PERIODS" = Table.Sort(
    #"NORMALIZE GL ACCOUNT NAME",
    {
     {"Period", Order.Ascending}
    }
    ),

    // === CREATE MONTH COLUMN (AS INTEGER) ===
    #"CREATE MONTH COLUMN" = Table.AddColumn(
    #"SORT PERIODS", 
    "Month", 
    each 
    Date.Month([Period]), 
    Int64.Type
    ),

    // === GROUP BY (MONTH) === 
    #"GROUP BY" = Table.Group(
    #"CREATE MONTH COLUMN", 
    {"Month"},          //  <--- GROUP KEY --- 
    
    // === COLUMN OPERATORS ===
    {
     {"Acct.", each List.Min([#"Acct."]), type text}, 
     {"Avg_COS", each List.Average([Sum of Amount]), type nullable number}
    }
    ),

    // === MoM DELTA ===
    #"MoM Delta" = Table.AddColumn(
    #"GROUP BY",
    "MoM Delta",
    each
    let
    curMonth  = [Month],
    prevMonth = if curMonth = 1 then 12 else curMonth -1,
    prevCOS   = Table.SelectRows(
    #"GROUP BY",
    each
    [Month] = prevMonth) {0}[Avg_COS]
    in
    ([Avg_COS] - prevCOS) / prevCOS,
    Percentage.Type
    )

in
    #"MoM Delta"

//  [END OF BLOCK]