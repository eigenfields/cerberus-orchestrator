/*  
    GL | Total Revenue Baseline (By Month)
    Created by: Andrew Fields, FMVA®
    Purpose: Average Revenue & Monthly Deltas
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = MCIS,  //  <--- CSV Reference ---

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // === Remove Top Rows ===
    #"Remove Top Rows" = Table.Skip(
    Source,
     5
    ),

    // === Remove Bottom Row Total ===
    #"Remove Bottom Row Total" = Table.RemoveLastN(
    #"Remove Top Rows",
     1
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Remove Bottom Row Total",
    {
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
     {"Period", type date}, 
     {"Acct. #", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // === Filter By Revenue Accounts ===
    #"Filter By Revenue Accounts" = Table.SelectRows(
    #"Explicit Type Casting", 
    each 
    (
     [#"Acct. #"] = "40200" or 
     [#"Acct. #"] = "40300" or 
     [#"Acct. #"] = "40400" or 
     [#"Acct. #"] = "40500" or 
     [#"Acct. #"] = "40525" or 
     [#"Acct. #"] = "40550" or
     [#"Acct. #"] = "40950"     
    )
    ),
    
    // === Group By ===
    #"Group By" = Table.Group(
    #"Filter By Revenue Accounts", 
    {"Period"},  //  <--- Period Grain --- 
    {
     {"Ttl_Revenue", each List.Sum([Sum of Amount]), type nullable number}
    }
    ),

    // === Sort Posted Periods ===
    #"Sort Posted Periods" = Table.Sort(
    #"Group By",
    {
     {"Period", Order.Ascending}
    }
    ),
    
    // === Create Month Column ===
    #"Inserted Month" = Table.AddColumn(
    #"Sort Posted Periods", 
    "Month", 
     each 
     Date.Month([Period]), 
     Int64.Type
    ),
    
    // === Fold To Monthly Grain ===
    #"Grouped Rows" = Table.Group(
    #"Inserted Month",
    {"Month"},  //  <--- Monthly Grain ---
    {
    {
     "Avg_Rev", 
     each 
     List.Average([Ttl_Revenue]), 
     type nullable number
    }
    }
    ),

    // === Sort By Month ===
    #"Sort By Month" = Table.Sort(
    #"Grouped Rows",
    {
     {"Month", Order.Ascending}
    }
    ),

    // ==========================================================
    // MoM DELTA
    // ==========================================================

    // === MoM Delta (Jan Wraps to Dec) ===
    #"MoM Delta" = Table.AddColumn(
    #"Sort By Month",
    "MoM_Delta",
     each
      let
       curMonth  = [Month],
       prevMonth = if curMonth = 1 then 12 else curMonth - 1,
       prevRev   = Table.SelectRows(
        #"Sort By Month",
        each [Month] = prevMonth
       ){0}[Avg_Rev]
      in
       ([Avg_Rev] - prevRev) / prevRev,
     Percentage.Type
    )

in
    #"MoM Delta"

//  [End of Block]