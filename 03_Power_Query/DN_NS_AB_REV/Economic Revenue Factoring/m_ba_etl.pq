/*
    NetSuite | m_ba_etl  (Billable Allocations -- two-fold)
    Created by: Andrew Fields, FMVA®
    Purpose: ETL Protocol
    Use Case:
    Billable Allocations (Monthly Grain)
    Monthly Revenue Forecasting

    METHOD: a two-step fold (Daily -> Monthly), PRACTICE via List.First, HRS via
    List.Sum. An explicit, row-level Experience -> Consulting roll-up (see
    PRACTICE NORMALIZATION below) keeps the Experience/Consulting split from
    riding on CSV row order.
    SG&A / "- None -" / blank rows are KEPT (diagnostic, and inert to the forecast,
    which sums only "Consulting" and "Engineering"). Source feed is
    HLV_PR_BA; ASSET/TYPE/B_CLASS are dropped and the billable
    filter (TIME_CLASS) applied.
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = HLV_PR_BA,  //  <--- Source Ref ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // --- Promote Headers ---
    #"Promote Headers" = Table.PromoteHeaders(
    Source,
     [PromoteAllScalars=true]
    ),

    // --- Drop Immaterial Cols ---
    #"Drop Immaterial Cols" = Table.RemoveColumns(
    #"Promote Headers",
     {"ASSET", "TYPE", "B_CLASS"}  //  <--- dropped by label ---
    ),

    // --- Explicit Type Casting ---
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Drop Immaterial Cols",
    {
     {"PID", type text},
     {"CLIENT", type text},
     {"PROJECT", type text},
     {"STATUS", type text},
     {"CONTRACT", type text},
     {"PRICE", type text},
     {"TCV", type number},
     {"ISO", type text},
     {"PRACTICE", type text},
     {"DEPT", type text},
     {"DISC", type text},
     {"HRS", type number},
     {"TIME_CLASS", type text},
     {"DATE", type date},
     {"START DATE", type date},
     {"EST END DATE", type date}
    }
    ),

    // --- Normalize PID (strip stray leading ';' from the NetSuite export; keeps PID canonical for the join) ---
    #"Normalize PID" = Table.TransformColumns(
    #"Explicit Type Casting",
    {{"PID", each if _ = null then null else Text.TrimStart(_, ";"), type text}}
    ),

    // --- Filter Out PTO ---
    #"Filter Out PTO" = Table.SelectRows(
    #"Normalize PID",
     each
     ([TIME_CLASS] = "Billable")  //  <--- Drops PTO hours from population ---
    ),

    // --- Drop Time Class ---
    #"Drop Time Class" = Table.RemoveColumns(
    #"Filter Out PTO",
     {"TIME_CLASS"}  //  <--- Dropped predecessor ---
    ),

    // ==========================================================
    // PRACTICE NORMALIZATION  (explicit, ROW-LEVEL -- order-independent)
    // ==========================================================
    // Experience is a delivery discipline that ROLLS UP to
    // Consulting. Done at the ROW level (before the fold), so the practice a
    // project lands in NEVER depends on the CSV's row order (List.First in the
    // fold would otherwise pick whichever row came first).
    //
    // SG&A / "- None -" / blank rows are deliberately KEPT, not dropped. They are
    // not revenue practices, but the model's forecast and its
    // practice split both sum m_rev_fcst by the EXPLICIT names "Consulting"
    // and "Engineering" only -- so these rows are INVISIBLE to the forecast
    // while staying VISIBLE in the table, as a standing diagnostic flag for
    // mis-classified projects ("why is this project sitting in SG&A?").
    //
    // Managed Services needs no rename here: that forecast line is pure GL
    // (acct 40300) and never reads this table.

    // --- Roll Experience into Consulting (order-independent) ---
    #"Map Practice" = Table.TransformColumns(
    #"Drop Time Class",
    {{"PRACTICE", each if _ = "Experience" then "Consulting" else _, type text}}
    ),

    // ==========================================================
    // GROUP BY (SCHEMA FOLD 1 -- DAILY)
    // ==========================================================

    // === Group By Daily ===
    #"Group By Daily" = Table.Group(
    #"Map Practice",
    {
     "PID",
     "DATE"
    },

    // === Grouping Criteria 1 ===
    {
     {"CLIENT", each List.First([CLIENT]), type nullable text},
     {"PROJECT", each List.First([PROJECT]), type nullable text},
     {"STATUS", each List.First([STATUS]), type nullable text},
     {"CONTRACT", each List.First([CONTRACT]), type nullable text},
     {"PRICE", each List.First([PRICE]), type nullable text},
     {"TCV", each List.First([TCV]), type nullable number},
     {"ISO", each List.First([ISO]), type nullable text},
     {"PRACTICE", each List.First([PRACTICE]), type nullable text},
     {"DEPT", each List.First([DEPT]), type nullable text},
     {"DISC", each List.First([DISC]), type nullable text},
     {"HRS", each List.Sum([HRS]), type nullable number},
     {"START DATE", each List.First([START DATE]), type nullable date},
     {"EST END DATE", each List.First([EST END DATE]), type nullable date}
    }
    ),

    // === Create Start of Month ===
    #"Create Start of Month" = Table.AddColumn(
    #"Group By Daily",
     "REV_MONTH",
     each Date.StartOfMonth([DATE]),
     type date
    ),

    // === Drop Predecessor Date ===
    #"Drop Predecessor Date" = Table.RemoveColumns(
    #"Create Start of Month",
     {"DATE"}
    ),

    // ==========================================================
    // GROUP BY (SCHEMA FOLD 2 -- MONTHLY)
    // ==========================================================

    // === Group By Monthly ===
    #"Group By Monthly" = Table.Group(
    #"Drop Predecessor Date",
    {
     "PID",
     "REV_MONTH"
    },

    // === Grouping Criteria 2 ===
    {
     {"CLIENT", each List.First([CLIENT]), type nullable text},
     {"PROJECT", each List.First([PROJECT]), type nullable text},
     {"STATUS", each List.First([STATUS]), type nullable text},
     {"CONTRACT", each List.First([CONTRACT]), type nullable text},
     {"PRICE", each List.First([PRICE]), type nullable text},
     {"TCV", each List.First([TCV]), type nullable number},
     {"ISO", each List.First([ISO]), type nullable text},
     {"PRACTICE", each List.First([PRACTICE]), type nullable text},
     {"DEPT", each List.First([DEPT]), type nullable text},
     {"DISC", each List.First([DISC]), type nullable text},
     {"HRS", each List.Sum([HRS]), type nullable number},
     {"PROJECT_START", each List.First([START DATE]), type nullable date},
     {"PROJECT_END", each List.First([EST END DATE]), type nullable date}
    }
    ),

    // ==========================================================
    // RATE CARD NORMALIZATION
    // ==========================================================

    // === Normalize Blended Rates ===
    #"Normalize Blended Rates" = Table.AddColumn(
    #"Group By Monthly",
    "Blended Rate",
     each
     let
     digits = Text.Select
     (
     [PRICE],
     {"0".."9"}
     )
     in
     if digits = "" then null
     else Number.FromText(digits),
     type number
    ),

    // === Merge Average Rates ===
    #"Merge Average Rates" = Table.NestedJoin(
    #"Normalize Blended Rates",
     {"PRICE"},
     Rate_Cards,          //  <--- Ancillary Table Ref ---
     {"Price"},
     "Rate_Cards",
     JoinKind.LeftOuter
    ),

    // === Expand Rate Cards ===
    #"Expand Rate Cards" = Table.ExpandTableColumn(
    #"Merge Average Rates",
     "Rate_Cards",
     {"Avg Rate"},
     {"Avg Rate"}
    ),

    // === Unify Rate Cards ===
    #"Unify Rate Cards" = Table.AddColumn(
    #"Expand Rate Cards",
     "PRICE2",
     each
     if [Blended Rate] = null
     then [Avg Rate]
     else [Blended Rate],
     type number
    ),

    // === Drop Rate Predecessors ===
    #"Drop Rate Predecessors" = Table.RemoveColumns(
    #"Unify Rate Cards",
    {
     "PRICE",
     "Blended Rate",
     "Avg Rate"
    }
    ),

    // ==========================================================
    // CURRENCY NORMALIZATION (USD)
    // ==========================================================

    // === Merge Spot Rates ===
    #"Merge Spot Rates" = Table.NestedJoin(
    #"Drop Rate Predecessors",
     {"ISO"},
     FX_Rates,          //  <--- Live Table Ref ---
     {"LookUp"},
     "FX_Rates",
     JoinKind.LeftOuter
    ),

    // === Expand Spot Rates ===
    #"Expand Spot Rates" = Table.ExpandTableColumn(
    #"Merge Spot Rates",
     "FX_Rates",
     {"FX Rate"},
     {"FX Rate"}
    ),

    // === TCV Conversion ===
    #"TCV Conversion" = Table.AddColumn(
    #"Expand Spot Rates",
    "TCV (USD)",
    each
    if [FX Rate] <> null
    then [TCV] * [FX Rate]
    else null,
    type number
    ),

    // === Rate Card Conversion ===
    #"Rate Card Conversion" = Table.AddColumn(
    #"TCV Conversion",
    "RATE (USD)",
    each
    if [FX Rate] <> null
    then [PRICE2] * [FX Rate]
    else null,
    type number
    ),

    // === Drop Predecessor Values ===
    #"Drop Predecessor Values" = Table.RemoveColumns(
    #"Rate Card Conversion",
    {
     "TCV",
     "ISO",
     "PRICE2",
     "FX Rate"
    }
    ),

    // ==========================================================
    // TIME & MATERIALS FORECASTING
    // ==========================================================

    // === Merge Contract Dimension ===
    #"Merge Contract Dimension" = Table.NestedJoin(
    #"Drop Predecessor Values",
     {"CONTRACT"},
     Contract_Dim,          //  <--- Live Table Ref ---
     {"Contract"},
     "Contract_Dim",
     JoinKind.LeftOuter
    ),

    // === Expand Contract Dimension ===
    #"Expand Contract Dimension" = Table.ExpandTableColumn(
    #"Merge Contract Dimension",
     "Contract_Dim",
     {"Forecast Flag"},
     {"Forecast Flag"}
    ),

    // === Forecasting Logic ===
    #"Forecasting Logic" = Table.AddColumn(
    #"Expand Contract Dimension",
    "EST_REV1",
    each
    if [Forecast Flag] = 1
    then [HRS] * [#"RATE (USD)"]
    else null,
    type number
    ),

    // === Drop Forecast Flag ===
    #"Drop Forecast Flag" = Table.RemoveColumns(
    #"Forecasting Logic",
     {"Forecast Flag"}
    ),

    // ==========================================================
    // FINAL COLUMN OUTPUTS
    // ==========================================================

    // === Final Column Order ===
    #"Final Column Order" = Table.ReorderColumns(
    #"Drop Forecast Flag",
    {
     "PID",
     "CLIENT",
     "PROJECT",
     "STATUS",
     "CONTRACT",
     "PRACTICE",
     "DEPT",
     "DISC",
     "HRS",
     "RATE (USD)",
     "TCV (USD)",
     "PROJECT_START",
     "PROJECT_END",
     "EST_REV1",
     "REV_MONTH"
    }
    ),

    // === Sort Rev Month ===
    #"Sort Rev Month" = Table.Sort(
    #"Final Column Order",
    {
     {"REV_MONTH", Order.Ascending}
    }
    )

in
    #"Sort Rev Month"

//  [End Of Block]
