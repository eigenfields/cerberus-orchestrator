/*  
    NetSuite | Independent Contractors (Allocations)
    Created by: Andrew Fields, FMVA®
    Use Case:
    Cost of Labor Forecasting (1099 ICs) 
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\col_hrs\HLV_PR_IC_Labor.csv"),  //  <--- PATH ---
    [
     Delimiter=",", 
     Columns=7, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )

in
    Source

//  [End of Block]