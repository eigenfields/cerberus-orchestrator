/*  
    GL | Monthly Average Revenue By Account
    Created by: Andrew Fields, FMVA®
    Purpose: Account-Level Seasonality Baselines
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
     {"Column4"}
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
     {"Acct.", type text},
     {"Acct. #", type text},
     {"Sum of Amount", type number}
    }
    ),

    // === Trim & Clean Account Names ===
    #"Trim & Clean Account Names" = Table.TransformColumns(
    #"Explicit Type Casting",
    {
     {"Acct.", each Text.AfterDelimiter(_, ": "), type text}
    }
    ),

    // === Filter By Revenue Accounts ===
    #"Filter By Revenue Accounts" = Table.SelectRows(
    #"Trim & Clean Account Names",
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

    // ==========================================================
    // MONTHLY GRAIN
    // ==========================================================

    // === Create Month Column ===
    #"Inserted Month" = Table.AddColumn(
    #"Filter By Revenue Accounts",
    "Month",
     each
     Date.Month([Period]),
     Int64.Type
    ),

    // ==========================================================
    // ACCOUNT-LEVEL SEASONALITY
    // ==========================================================

    // === Group By Month & Account ===
    #"Group By" = Table.Group(
    #"Inserted Month",
    {"Month", "Acct."},
    {
     {"Acct_Num", each List.Min([#"Acct. #"]), type nullable text},
     {"Avg_Rev", each List.Average([Sum of Amount]), type nullable number}
    }
    ),

    // === Sort By Month, Then Account ===
    #"Sort" = Table.Sort(
    #"Group By",
    {
     {"Month", Order.Ascending},
     {"Acct_Num", Order.Ascending}
    }
    ),

    // ==========================================================
    // MoM DELTA BY ACCOUNT
    // ==========================================================

    // === MoM Delta Per Account (Jan Wraps to Dec) ===
    #"MoM Delta" = Table.AddColumn(
    #"Sort",
    "MoM_Delta",
     each
      let
       curMonth  = [Month],
       acct      = [Acct_Num],
       prevMonth = if curMonth = 1 then 12 else curMonth - 1,
       prevRows  = Table.SelectRows(
        #"Sort",
        each [Month] = prevMonth and [Acct_Num] = acct
       ),
       prevRev   = if Table.IsEmpty(prevRows) or prevRows{0}[Avg_Rev] = 0
        then null
        else prevRows{0}[Avg_Rev]
      in
       if prevRev = null
        then null
        else ([Avg_Rev] - prevRev) / prevRev,
     Percentage.Type
    )

in
    #"MoM Delta"

//  [End of Block]
