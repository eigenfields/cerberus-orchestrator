/*  
    NetSuite | Allocation Based Forecast
    Created by: Andrew Fields, FMVA®
    Purpose: ETL Protocol
    Grain: Project x Month
    Use: Revenue Forecasting | T&M + Fixed Fee
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = m_ba_etl,  //  <--- Time & Materials Forecast ---

    // ==========================================================
    // SCHEMA MERGING
    // ==========================================================

    // === Merge Queries (Economic Revenue Factoring → T&M Forecast) ===
    #"Merge Queries" = Table.NestedJoin(
    Source,
     {"PID"},  //  <--- Join Key ---
     erf_etl,
     {"PID"},
     "erf_etl",
     JoinKind.LeftOuter
    ),

    // === Expand erf_etl ===
    #"Expand erf_etl" = Table.ExpandTableColumn(
    #"Merge Queries",
    "erf_etl",  //  <--- Reference Query ---
    {
    "FMRB",
    "LMRB",
    "Ttl_Rev_Rec",
    "ActiveMonths",
    "LMRB_Rev",
    "ActiveQuarters",
    "ARPM",
    "ARPQ"
    },
    {
    "FMRB",
    "LMRB",
    "Ttl_Rev_Rec",
    "ActiveMonths",
    "LMRB_Rev",
    "ActiveQuarters",
    "ARPM",
    "ARPQ"
    }
    ),

    // === Merge Contract Dimension ===
    #"Merge Contract Dimension" = Table.NestedJoin(
    #"Expand erf_etl",
     {"CONTRACT"},
     Contract_Dim,  //  <--- Contract Dimension ---
     {"Contract"},
     "Contract_Dim",
     JoinKind.LeftOuter
    ),

    // === Expand Contract Dimension ===
    #"Expand Contract Dimension" = Table.ExpandTableColumn(
    #"Merge Contract Dimension",
     "Contract_Dim",
     {"Forecast_Method"},
     {"Forecast_Method"}
    ),

    // === Merge Monthly Actuals (m_erf → allocation-based forecast) ===
    #"Merge m_erf" = Table.NestedJoin(
    #"Expand Contract Dimension",
     {"PID", "REV_MONTH"},  //  <--- Composite Join Key ---
     m_erf,
     {"PID", "Period"},
     "m_erf",
     JoinKind.LeftOuter
    ),

    // === Expand m_erf ===
    #"Expand m_erf" = Table.ExpandTableColumn(
    #"Merge m_erf",
     "m_erf",
     {"MonthNetRev"},
     {"MonthNetRev"}
    ),

    // ==========================================================
    // FORECASTING
    // ==========================================================
    // NOTE ON GRAIN: the source (m_ba_etl) is PID x REV_MONTH (one row per project-
    // month; PRACTICE folded via List.First). Every dollar -- the T&M EST_REV1 and
    // the NON-T&M figures (actuals MonthNetRev, ARPM/ARPQ/Milestone) -- is already a
    // whole project-month value at this grain, so NONE are hours-share split.

    // === Add Completion Pct ===
    #"Add Completion_Pct" = Table.AddColumn(
    #"Expand m_erf",
    "Completion_Pct",
     each
     if [#"TCV (USD)"] = null
     or [#"TCV (USD)"] = 0  then null
     else [Ttl_Rev_Rec] / [#"TCV (USD)"],
     Percentage.Type
    ),

    // === Add Remaining TCV ===
    // Nulls Ttl_Rev_Rec treated as zero so TCV flows through
    // for contracted-but-not-yet-billed projects.
    #"Add Remaining_TCV" = Table.AddColumn(
    #"Add Completion_Pct",
    "Remaining_TCV",
     each
     if [#"TCV (USD)"]   = null then null
     else if [Ttl_Rev_Rec] = null then [#"TCV (USD)"]
     else [#"TCV (USD)"] - [Ttl_Rev_Rec],
     Currency.Type
    ),

    // === Add Months Remaining ===
    #"Add Months_Remaining" = Table.AddColumn(
    #"Add Remaining_TCV",
    "Months_Remaining",
     each
     let
         anchor =
             if   [LMRB] = null
             then [PROJECT_START]
             else Date.StartOfMonth(Date.AddMonths([LMRB], 1)),
         span   =
             if anchor = null
             or [PROJECT_END] = null then null
             else ((Date.Year([PROJECT_END])  - Date.Year(anchor))  * 12)
                + ((Date.Month([PROJECT_END]) - Date.Month(anchor))) + 1
     in
         if span = null  then null
         else if span <= 0 then 0
         else span,
     Int64.Type
    ),

    // === Add Forecasted Revenue ===
    // PROJECT_START gate prevents pre-start revenue.
    // STATUS = "Tentative" excluded from forward forecast
    // (historical actuals still pass through via the Actuals branch).
    // Grain is one row per project-month, so every dollar is already a whole
    // project-month figure -- NO hours-share split on any branch.
    #"Add FCST_REV" = Table.AddColumn(
    #"Add Months_Remaining",
    "FCST_REV",
     each
         // --- Actuals: All Methods (REV_MONTH <= LMRB w/ Booked Revenue) ---
         // Actuals pass through regardless of current STATUS because they happened.
         if   [LMRB] <> null
         and  [REV_MONTH] <= [LMRB]
         and  [MonthNetRev] <> null              then [MonthNetRev]

         // --- Tentative Status Excluded from Forward Forecast ---
         else if [STATUS] = "Tentative"          then null

         // --- Pre-Start Gate (Don't Forecast Before PROJECT_START) ---
         else if [PROJECT_START] <> null
              and [REV_MONTH] < [PROJECT_START]  then null

         // --- T&M Forward Forecast ---
         else if [Forecast_Method] = "TM"        then
             if   [PROJECT_END] <> null
                  and [REV_MONTH] > [PROJECT_END] then null
             else [EST_REV1]

         // --- ARPM Forward Forecast ---
         else if [Forecast_Method] = "ARPM"       then
             if   [PROJECT_END] <> null
                  and [REV_MONTH] > [PROJECT_END] then null
             else if [Remaining_TCV]  = null       then null
             else if [Remaining_TCV]  <= 0         then null
             else if [Months_Remaining] = null     then null
             else if [Months_Remaining] <= 0       then null
             else [Remaining_TCV] / [Months_Remaining]

         // --- ARPQ Forward Forecast ---
         else if [Forecast_Method] = "ARPQ"       then
             if   [PROJECT_END] <> null
                  and [REV_MONTH] > [PROJECT_END] then null
             else if [Remaining_TCV]  = null       then null
             else if [Remaining_TCV]  <= 0         then null
             else if [Months_Remaining] = null     then null
             else if [Months_Remaining] <= 0       then null
             else [Remaining_TCV] / [Months_Remaining]

         // --- Milestone Forward Forecast ---
         else if [Forecast_Method] = "Milestone"  then
             if   [PROJECT_END] <> null
                  and [REV_MONTH] > [PROJECT_END] then null
             else if [Remaining_TCV]  = null       then null
             else if [Remaining_TCV]  <= 0         then null
             else if [Months_Remaining] = null     then null
             else if [Months_Remaining] <= 0       then null
             else [Remaining_TCV] / [Months_Remaining]

         else null,
     Currency.Type
    ),

    // === Add Forecast Type Flag ===
    #"Add FCST_TYPE" = Table.AddColumn(
    #"Add FCST_REV",
    "FCST_TYPE",
     each
     if   [LMRB] = null              then "Forecast"
     else if [REV_MONTH] <= [LMRB]   then "Actual"
     else                                  "Forecast",
     type text
    ),

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    #"Add FCST_TYPE",
    {
     "EST_REV1",
     "FMRB",
     "LMRB_Rev",
     "ActiveQuarters",
     "ARPQ",
     "Forecast_Method",
     "MonthNetRev"
    }
    ),

    // === Final Column Order ===
    #"Final Column Order" = Table.ReorderColumns(
    #"Drop Immaterial Columns",
    {
     "PID",
     "CLIENT",
     "PROJECT",
     "CONTRACT",
     "STATUS",
     "PRACTICE",
     "DEPT",
     "DISC",
     "HRS",
     "RATE (USD)",
     "TCV (USD)",
     "Ttl_Rev_Rec",
     "Remaining_TCV",
     "Completion_Pct",
     "PROJECT_START",
     "PROJECT_END",
     "ActiveMonths",
     "Months_Remaining",
     "LMRB",
     "ARPM",
     "FCST_REV",
     "FCST_TYPE",
     "REV_MONTH"
    }
    ),

    // === Sort Rev_Month (Oldest to Newest) ===
    #"Sort Rev_Month" = Table.Sort(
    #"Final Column Order",
    {
     {"REV_MONTH", Order.Ascending}
    }
    )

in
    #"Sort Rev_Month"

//  [End of Block]