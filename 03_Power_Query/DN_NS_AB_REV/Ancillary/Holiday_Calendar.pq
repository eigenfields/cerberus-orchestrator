/*
    Holiday Calendar | Forecasting Dimension
    Author: Andrew Fields, FMVA®
    Use Case: Calculation of working days 
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Excel.Workbook(
    File.Contents
     ("C:\FPA\02_Cerebro\01_PDW\Ancillary\Holiday_Calendar.xlsx"),  //  <--- path ---
    null, 
    true
    ),

    hol_cal_Table = Source
    {[Item="hol_cal",Kind="Table"]}
    [Data],

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // --- Explicit Type Casting ---
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    hol_cal_Table,
    {
     {"h_date", type date}, 
     {"h_dow", Int64.Type}, 
     {"holiday", type text}
    }
    )

in
    #"Explicit Type Casting"

//  [End of Block]