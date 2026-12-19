/*  
    NetSuite | Consolidated Income Statement By Practice
    Created by: Andrew Fields, FMVA®
    Use: (CIS_BP) Source Data [Master] Revenue Build
    Notes:
    Shared between the AB_REV & CoLF Nodes
    as the practice grain GL data for revenue and labor costs
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================    

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\rev_hrs\CIS_BP.csv"),
    [
     Delimiter=",", 
     Columns=6, 
     Encoding=1252, 
     QuoteStyle=QuoteStyle.Csv
    ]
    )


in
    Source

//  [End of Block]