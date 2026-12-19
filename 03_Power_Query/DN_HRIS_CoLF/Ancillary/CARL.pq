/*  
    CARL | Comprehensive Account Resource Locator
    Created by: Andrew Fields, FMVA®
    Purpose: Account mapping
    Use Case:
    Cost of labor forecasting 
    and computing raw labor cost / a burden rate
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.CurrentWorkbook()

    {[Name="CARL"]}  //  <--- Live Ancillary Table ---
    [Content],

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // --- Explicit Type Casting ---
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    Source,
    {
     {"Census", type text}, 
     {"H1", type text}, 
     {"H2", type text}, 
     {"Acct_No", type text}, 
     {"Acct.", type text}, 
     {"Burden_Flag", type number}
    }
    )

in
    #"Explicit Type Casting"

//  [End of Block]