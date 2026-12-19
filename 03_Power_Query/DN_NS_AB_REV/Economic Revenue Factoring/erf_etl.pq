/*  
    NetSuite | Economic Revenue Factoring
    Created by: Andrew Fields, FMVA®
    Purpose: ETL Protocol
    Grain: Project Level
    Use: Revenue Forecasting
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

    // === Project Baseline ===
    #"Project Baseline" = Table.Group(
    #"Keep Active Months",
    {"PID"},
    {
     {"Project",        each List.First([Customer]),  type nullable text},
     {"FMRB",          each List.Min([Period]),       type nullable date},
     {"LMRB",          each List.Max([Period]),       type nullable date},
     {"Ttl_Rev_Rec",   each List.Sum([MonthNetRev]),  Currency.Type},
     {"ActiveMonths",  each Table.RowCount(_),        Int64.Type},

     {"LMRB_Rev",      each
         let
             lmrb     = List.Max([Period]),
             lmrbRows = Table.SelectRows(_, each [Period] = lmrb)
         in
             List.Sum(lmrbRows[MonthNetRev]),
         Currency.Type
     },

     {"ActiveQuarters", each
         let
             WithQKey  = Table.AddColumn(_, "QKey",
                             each Text.From(Date.Year([Period])) & "Q" &
                                  Text.From(Date.QuarterOfYear([Period]))),
             ByQuarter = Table.Group(WithQKey, {"QKey"},
                             {{"QNet", each List.Sum([MonthNetRev]), type number}}),
             ActiveQ   = Table.SelectRows(ByQuarter, each [QNet] <> 0)
         in
             Table.RowCount(ActiveQ),
         Int64.Type
     }
    }
    ),

    // === Economic Average Revenue Per Month ===
    #"Add ARPM" =
    Table.AddColumn(
    #"Project Baseline",
    "ARPM",
     each
     if [ActiveMonths] = null
     or [ActiveMonths] = 0 then null
     else [Ttl_Rev_Rec] / [ActiveMonths],
     Currency.Type
    ),

    // === Economic Average Revenue Per Quarter ===
    #"Add ARPQ" =
    Table.AddColumn(
    #"Add ARPM",
    "ARPQ",
     each
     if [ActiveQuarters] = null
     or [ActiveQuarters] = 0 then null
     else [Ttl_Rev_Rec] / [ActiveQuarters],
     Currency.Type
    )

in
    #"Add ARPQ"

//  [End of Block]