/*  
    NetSuite | HLV_PR_BA
    Created by: Andrew Fields, FMVA®
    Use: Revenue & Time Source Data [Master]
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\rev_hrs\HLV_PR_BA.csv"),  //  <--- SOURCE CSV ---
    [
     Delimiter=",", 
     Columns=19, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )

in
    Source

//  [End of Block]