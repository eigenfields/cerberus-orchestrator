/*  
    GL | Revenue By Practice
    Created by: Andrew Fields, FMVA®
    Purpose: GL Actuals By Practice
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = CIS_BP,  //  <--- CSV Reference ---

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
     {"Practice", type text}, 
     {"Acct.", type text}, 
     {"Acct. #", type text}, 
     {"Type", type text}, 
     {"Sum of Amount", type number}
    }
    ),

    // === Filter By Revenue Only ===
    #"Filter By Revenue Only" = Table.SelectRows(
    #"Explicit Type Casting", 
     each 
     Text.StartsWith([#"Acct. #"], "40")  //  <--- Revenue Accounts ---
    ),

    // === Filter By Practice ===
    #"Filter By Practice" = Table.SelectRows(
    #"Filter By Revenue Only", 
     each 
     ([Practice] <> "- None -" and [Practice] <> "Experience")
    ),

    // === Group By Period & Practice ===
    #"Group By Period & Practice" = Table.Group(
    #"Filter By Practice", 
     {"Period", "Practice"},  //  <--- Grouping Criteria --- 
    {
     {"Amount", each List.Sum([Sum of Amount]), type nullable number}
    }
    ),

    // === Sort Oldest to Newest ===
    #"Sort Oldest to Newest" = Table.Sort(
    #"Group By Period & Practice",
    {
     {"Period", Order.Ascending}  //  <--- Oldest to Newest ---
    }
    )

in
    #"Sort Oldest to Newest"

//  [End of Block]