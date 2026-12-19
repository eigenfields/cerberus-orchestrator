/*
    Parameters Table (Cost of Labor Forecast)
    Author: Andrew Fields, FMVA®
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.CurrentWorkbook()

    {[Name="Params"]}  //  <--- Live Table Ref ---
    [Content],
    
    // ==========================================================
    // EXPLICIT TYPECASTING
    // ==========================================================      
    
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    Source,
    {
     {"Params", type text}, 
     {"Date", type date}, 
     {"Figure", type number}
    }
    )

in
    #"Explicit Type Casting"

//  [End of Block]