/*  
    NetSuite | Economic Revenue Factoring (Monthly)
    Created by: Andrew Fields, FMVA®
    Purpose: ETL Protocol
    Grain: Project + Month Level
    Use: Revenue Forecasting | Monthly Actuals
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = RBC,  //  <--- Source CSV Ref ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === Drop Top Rows ===
    #"Drop Top Rows" = Table.Skip(
    Source,
     6
    ),

    // === Drop Bottom Row ===
    #"Drop Bottom Row" = Table.RemoveLastN(
    #"Drop Top Rows",
     1
    ),

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    #"Drop Bottom Row",
     [PromoteAllScalars=true]
    ),

    // === Scrub Column Names ===
    #"Scrub Column Names" = Table.TransformColumnNames(
    #"Promote Headers",
     each Text.Trim(_)
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Scrub Column Names",
    {
     "Roll-Up",
     "Price level",
     "Contract Type",
     "Acct. Name",
     "Acct. #"
    }
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Drop Immaterial Columns",
    {
     {"PID", type text},
     {"Customer", type text},
     {"Amount", type number},
     {"Period", type date}
    }
    ),

    // === Normalize PID (strip stray leading ';' from the NetSuite export; keeps PID canonical for the join) ===
    #"Normalize PID" = Table.TransformColumns(
    #"Explicit Type Casting",
    {{"PID", each if _ = null then null else Text.TrimStart(_, ";"), type text}}
    ),

    // === Drop GL Detail Accounts ===
    #"Drop GL Detail Accounts" = Table.SelectRows(
    #"Normalize PID",
     each
    (
     [Customer] <> "- No Entity -"
     and
     [Customer] <> "IC_Halvern, LLC"
    )
    ),

    // ==========================================================
    // AGGREGATION
    // ==========================================================

    // === Monthly Net by Project ===
    #"Monthly Net by Project" = Table.Group(
    #"Drop GL Detail Accounts",
    {
     "PID",
     "Customer",
     "Period"
    },
    {
     {"MonthNetRev", each List.Sum([Amount]), Currency.Type}
    }
    ),

    // === Only Keep Active Months ===
    #"Keep Active Months" = Table.SelectRows(
    #"Monthly Net by Project",
     each [MonthNetRev] <> 0
    ),

    // === Drop Customer (Not Needed at This Grain) ===
    #"Drop Customer" = Table.RemoveColumns(
    #"Keep Active Months",
    {"Customer"}
    )

in
    #"Drop Customer"

//  [End of Block]