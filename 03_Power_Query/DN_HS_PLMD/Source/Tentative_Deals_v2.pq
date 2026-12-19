/*  
    NetSuite | Tentative Deals
    Created by: Andrew Fields, FMVA®
    Purpose: Tentative projects with no hours worked
    Use: Exclusion List (Pipeline Forecast)
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Csv.Document(
    File.Contents
    ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\crm_pipeline\Tentative_Deals.csv"),  //  <--- PATH ---
    [
     Delimiter=",", 
     Columns=8, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    ),

    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    Source, 
     [PromoteAllScalars=true]
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Promote Headers",
    {
     "Time Class", 
     "Start Date", 
     "Actual End Date", 
     "Est End Date"
    }
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Drop Immaterial Columns",
    {
     {"PID", type text}, 
     {"Client", type text}, 
     {"Status", type text}, 
     {"Actual Work", type number}
    }
    ),
    
    // === Strip PR Prefix (Join Key) ===
    #"Strip PR Prefix" = Table.TransformColumns(
    #"Explicit Type Casting", 
    {
     {"PID", each Text.AfterDelimiter(_, "PR"), type text}
    }
    ),
    
    // === Exclude Projects With Hours Worked ===
    #"Actual Work Is Zero" = Table.SelectRows(
    #"Strip PR Prefix", 
     each 
     [Actual Work] = 0),
    
    // === Define Join Key Type ===
    #"Define Join Key Type" = Table.TransformColumnTypes(
    #"Actual Work Is Zero",
    {
     {"PID", type text}
    }
    )

in
    #"Define Join Key Type"