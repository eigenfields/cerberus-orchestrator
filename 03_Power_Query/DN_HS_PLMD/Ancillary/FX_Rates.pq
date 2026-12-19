/*  
    Workbook | FX_Rates
    Created by: Andrew Fields, FMVA®
    Purpose: Rate Lookup (Currency Conversions)
*/

let
    
    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.CurrentWorkbook()
    
    {[Name="FX_Rates"]}  // <--- Live Ancillary Table ---
    [Content],
    
    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // === Drop MS Data Type Column ===
    #"Drop MS Data Type Column" = Table.RemoveColumns(
    Source,
     {"Pair"}
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Drop MS Data Type Column",
    {
     {"FX Rate", type number}, 
     {"LookUp", type text}
    }
    )

in
    #"Explicit Type Casting"

//  [END OF BLOCK]