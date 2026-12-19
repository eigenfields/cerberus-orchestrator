/*  
    NetSuite | Monthly Consolidated Income Statement (MCIS)
    Created by: Andrew Fields, FMVA®
    Use: (MCIS) Source Data [Master]
    Cost of Labor Variant
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================   

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\col_hrs\MCIS_CoL.csv"),  //  <--- PATH ---
    [
     Delimiter=",", 
     Columns=5, 
     Encoding=1252, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )

in
    Source

//  [End of Block]