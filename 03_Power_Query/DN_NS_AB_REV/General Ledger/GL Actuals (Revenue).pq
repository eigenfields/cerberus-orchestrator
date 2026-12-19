/*  
    GL | Actuals (Revenue)
    Created by: Andrew Fields, FMVA®
    Purpose: Current FY Actuals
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

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    #"Remove Bottom Row Total", 
     [PromoteAllScalars=true]
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Promote Headers",
    {
     {"Period", type date}, 
     {"Acct.", type text}, 
     {"Acct. #", type text}, 
     {"Type", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // === Create Year Column ===
    #"Create Year Column" = Table.AddColumn(
    #"Explicit Type Casting", 
    "Year", 
     each 
     Date.Year([Period]), 
     Int64.Type
    ),

    // === Filter By Fiscal Year ===
    // Should contain PFY & CFY only
    #"Filter By Fiscal Year" = Table.SelectRows(
    #"Create Year Column", 
     each 
     [Year] = 2025  //  <--- Prior FY --- 
     or
     [Year] = 2026  //  <--- Current FY ---
    ),

    // === Filter By Revenue Accounts ===
    #"Filter By Revenue Accounts" = Table.SelectRows(
    #"Filter By Fiscal Year", 
     each 
     Text.StartsWith
     ([#"Acct. #"], "40")  //  <--- Revenue Accounts ---
    ),

    // === Trim Accounting Lines ===
    #"Trim Accounting Lines" = Table.TransformColumns(
    #"Filter By Revenue Accounts", 
    {
     {"Acct.", each Text.AfterDelimiter(_, ": "), type text}
    }
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Trim Accounting Lines",
    {
     "Type", 
     "Year"
    }
    ),
    
    // === Sort Oldest to Newest ===
    #"Sort Oldest to Newest" = Table.Sort(
    #"Drop Immaterial Columns",
    {{"Period", Order.Ascending}}
    )

in
    #"Sort Oldest to Newest"

//  [End of Block]