/*  
    Workbook | Contract Dimension
    Created by: Andrew Fields, FMVA®
    Purpose: 
    Binary contract dimension trigger
    for time and materials forecasting logic 
    that is applied prior to other contract types
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================
    
    Source = Excel.CurrentWorkbook()
     
     {[Name="Contract_Dim"]}  //  <--- Live Table Ref ---
     [Content],
    
    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================    

    // --- Explicit Type Casting ---
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    Source,
    {
     {"Contract", type text}, 
     {"Forecast Flag", Int64.Type},
     {"Forecast_Method", type text}
    }
    )

in
    #"Explicit Type Casting"

//  [End Of Block]