/*  
    Workbook | Rate Cards
    Created by: Andrew Fields, FMVA®
    Purpose: 
    Rate cards researched from NetSuite
    Used to replace text prices in [Price] field
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.CurrentWorkbook()

     {[Name="Rate_Cards"]}         // <--- Live Table Ref ---
     [Content],

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // --- Explicit Type Casting ---
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    Source,
    {
     {"Price", type text}, 
     {"Avg Rate", type number}
    }
    )

in
    #"Explicit Type Casting"

//  [End Of Block]