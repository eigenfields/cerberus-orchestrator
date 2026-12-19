/*  
    GL | Average Revenue By Account
    Created by: Andrew Fields, FMVA®
    Purpose: Forecasting Baselines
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
     [#"Acct. #"] = "40550" or
     [#"Acct. #"] = "40950"
    )
    ),
    
    // === Group By ===
    #"Group By" = Table.Group(
    #"Filter By Revenue Accounts",
    {"Acct."},
    {
     {"Acct_Num", each List.Min([#"Acct. #"]), type nullable text},
     {"Avg_Rev", each List.Average([Sum of Amount]), type nullable number}
    }
    ),

    // ==========================================================
    // COMMON SIZE
    // ==========================================================

    // === Common Size % (Avg_Rev / Total Avg_Rev) ===
    #"Common Size" = Table.AddColumn(
    #"Group By",
    "Rev_%",
     each [Avg_Rev] / List.Sum(#"Group By"[Avg_Rev]),
     Percentage.Type
    )

in
    #"Common Size"

//  [End of Block]