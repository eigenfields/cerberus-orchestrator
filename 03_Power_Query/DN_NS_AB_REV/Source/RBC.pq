/*  
    NetSuite | Revenue By Client (RBC)
    Created by: Andrew Fields, FMVA®
    Use: (RBC) Source Data [Master]
*/

let
    
    // ==========================================================
    // SOURCE
    // ==========================================================    
  
    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\rev_hrs\RBC.csv"),  //  <--- SOURCE CSV ---
    [
     Delimiter=",", 
     Columns=9, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )

in
    Source

//  [End of Block]