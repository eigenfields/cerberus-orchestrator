/*
    Parameters Table
    Author: Andrew Fields, FMVA®
*/

let
    
    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.CurrentWorkbook()
     {[Name="Params"]}              //  <--- Live Sheet Reference ---
    [Content],

    // ==========================================================
    // EXPLICIT TYPECASTING
    // ==========================================================    

    #"Explicit Type Casting" = Table.TransformColumnTypes(
    Source,
    {
     {"Params", type text}, 
     {"Date", type date},
     {"Figure", Int64.Type}
    }
    )

in
    #"Explicit Type Casting"