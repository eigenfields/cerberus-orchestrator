/*  
    Deel | Employee Roster
    Created by: Andrew Fields, FMVA®
    Use Case:
    Cost of Labor Forecasting (FTEs) 
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\col_hrs\HLV_PR_RSTR.csv"),  //  <--- PATH ---
    [
     Delimiter=",", 
     Columns=24, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )

in
    Source

//  [End of Block]