/*
    HubSpot | Monthly Backlog Forecast
    Purpose: Backlog Forecast (Open & Tentative Deals)
    Author: Andrew Fields, FMVA®
*/

let

    // ==========================================================
    // REPORT PARAMETERS  (Ancillary > Params table, connection-only)
    // ==========================================================
    // Keys are snake_case in the HubSpot Params table (start_date / end_date /
    // horizon_start) -- same loaded query PoP reads. Date.From guards the type.

    // === Time Controls ===
    ParamsTbl    = Params,
    Start_Date   = Date.From( ParamsTbl{[Params="start_date"]}[Date] ),
    End_Date     = Date.From( ParamsTbl{[Params="end_date"]}[Date] ),
    HorizonStart = Date.From( ParamsTbl{[Params="horizon_start"]}[Date] ),

    // === Forecast Controls ===
    HorizonMonths = ParamsTbl{[Params="horizon_months"]}[Figure],   // cell-driven; Figure typed Int64 in the Params query

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Qualified_Pipeline,  //  <--- live query ref ---

    // ==========================================================
    // SCHEMA CLEANING
    // ==========================================================

    // === Drop Immaterial Cols ===
    // Skinny the table BEFORE the spread loop -- less width carried = faster refresh.
    #"Drop Immaterial Cols" = Table.RemoveColumns(
    Source,
    {
     "owner",
     "gtm_lead",
     "delivery_lead",
     "close_date",
     "days_to_close",
     "drtn",
     "days_in_sql",
     "days_in_pitching",
     "days_in_negotiating",
     "days_in_contracting",
     "review_flag",
     "client_type",
     "created_on",
     "expected_close",
     "sell_rate",
     "est_hours"
    }
    ),

    // ==========================================================
    // REPORT FILTERING & SORTING
    // ==========================================================

    // === Filter Report Horizon (Overlap Logic) ===
    #"Filter Report Horizon" = Table.SelectRows(
    #"Drop Immaterial Cols",
     each
     [start_date] <= End_Date
     and [est_end_date] >= Start_Date
    ),

    // === Sort End Dates (Oldest to Newest) ===
    #"Sort End Dates" = Table.Sort(
    #"Filter Report Horizon",
    {
     {"est_end_date", Order.Ascending}
    }
    ),

    // ==========================================================
    // MONTHLY FORECASTING LOOP (PRO-RATA ALLOCATION)
    // ==========================================================
    // Qualified_Pipeline already ships a clean column order, so the Rev_ month
    // columns just append after it -- no pre-forecast reorder step is needed.

    ForecastWithMonths = List.Accumulate(
    {0..HorizonMonths-1},
    #"Sort End Dates",
     (state, i) =>
     let

     monthStart = Date.AddMonths(HorizonStart, i),
     monthEnd   = Date.EndOfMonth(monthStart),
     colName    = "Rev_" & Date.ToText(monthStart, "MMM_yyyy"),
     newTable   = Table.AddColumn(
     state,
     colName,
     each
     let

    // === Deal Span ===
     dealStart = [start_date],
     dealEnd   = [est_end_date],
     totalDays = Duration.Days(dealEnd - dealStart) + 1,

    // === Overlap Window ===
     ovStart =
     if totalDays <= 0
     then null
     else List.Max({dealStart, monthStart}),

     ovEnd =
     if totalDays <= 0
     then null
     else List.Min({dealEnd, monthEnd}),

     overlapDays =
     if totalDays <= 0
     or ovStart = null
     or ovEnd = null
     or ovEnd < ovStart
     then 0
     else Duration.Days(ovEnd - ovStart) + 1,

    // === Pro-rata Allocation ===
     allocated =
     if [weighted_tcv] = null
     or totalDays <= 0
     then 0
     else [weighted_tcv] * (overlapDays / totalDays)
     in allocated,
     type number
    )
     in
     newTable
    ),

    // ==========================================================
    // FINAL OUTPUT
    // ==========================================================
    // owner and created_on were already dropped before the spread (Drop Immaterial
    // Cols); Qualified_Pipeline keeps them for lead-generation analysis.

    // === Sort Oldest to Newest ===
    #"Sorted Rows" = Table.Sort(
    ForecastWithMonths,
    {
     {"start_date", Order.Ascending}
    }
    )

in
    #"Sorted Rows"

//  [End of Block]
