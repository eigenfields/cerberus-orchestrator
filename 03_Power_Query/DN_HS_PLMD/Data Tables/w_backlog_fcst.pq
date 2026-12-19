/*
    HubSpot | Weekly Backlog Forecast  (LONG)
    Purpose: Backlog Forecast (Open & Tentative Deals) -- 52-week working-day spread,
    LONG: one row per deal x active week.
    Author: Andrew Fields, FMVA®
*/

let

    // ==========================================================
    // REPORT PARAMETERS  (Ancillary > Params table, connection-only)
    // ==========================================================
    // week_anchor  = first Monday on/after the 1st of the current month. It holds
    //                all month and rolls at month-change (the month-fixed frame, so
    //                the node always carries the full current month for the weekly reporting to snapshot).
    // horizon_weeks = 52 (Figure col, Int64 at source).

    // === Time Controls ===
    ParamsTbl    = Params,
    WeekAnchor   = Date.From( ParamsTbl{[Params="week_anchor"]}[Date] ),
    HorizonWeeks = ParamsTbl{[Params="horizon_weeks"]}[Figure],
    HorizonEnd   = Date.AddDays( WeekAnchor, (HorizonWeeks - 1) * 7 + 4 ),   // last week's Friday

    // ==========================================================
    // WORKING-DAY ENGINE  (NETWORKDAYS via the holiday calendar)
    // ==========================================================
    // Revenue spreads over WORKING days (Mon-Fri minus holidays), NOT calendar days.
    //
    // FRAME vs COUNT -- two different things, both right:
    //   * The week FRAME is Mon-Sun, labelled by its SUNDAY (to align with the weekly-reporting workbook).
    //   * The COUNT inside each week is Mon-Fri only (the money never earns on a weekend).

    // === Holiday list ===
    Holidays = List.Buffer( List.Transform( hol_cal[h_date], Date.From ) ),   // buffered once -> Holiday_Calendar.xlsx read a single time, not re-pulled per lookup

    // === NetWorkDays (inclusive; Mon-Fri minus holidays) ===
    NetWorkDays = (s as date, e as date) as number =>
        if e < s then 0
        else List.Count(
            List.Select(
                List.Dates( s, Duration.Days(e - s) + 1, #duration(1,0,0,0) ),
                each Date.DayOfWeek(_, Day.Monday) < 5 and not List.Contains(Holidays, _)
            )
        ),

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Qualified_Pipeline,  //  <--- live query ref ---

    // ==========================================================
    // SCHEMA CLEANING
    // ==========================================================

    // === Drop Immaterial Cols ===
    // Lean the table before the spread.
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
    // REPORT FILTERING
    // ==========================================================

    // === Filter Report Horizon (Overlap Logic) ===
    #"Filter Report Horizon" = Table.SelectRows(
    #"Drop Immaterial Cols",
     each
     [start_date] <= HorizonEnd
     and [est_end_date] >= WeekAnchor
    ),

    // === Total Working Days (per deal; the pro-rata denominator) ===
    // Computed ONCE per deal here, NOT inside the weekly loop, so the pass stays fast.
    #"Add Total WD" = Table.AddColumn(
    #"Filter Report Horizon",
    "total_wd",
     each NetWorkDays( [start_date], [est_end_date] ),
     Int64.Type
    ),

    // ==========================================================
    // WEEKLY SPREAD -> LONG  (one record per deal x ACTIVE week)
    // ==========================================================
    // For each deal, walk the 52-week grid. For every week the deal is actually
    // working (Mon-Fri overlap > 0), emit one record:
    //    week_end = that week's SUNDAY  (the weekly-reporting label; the FRAME)
    //    rev      = weighted_tcv x (working days THIS week / total_wd)
    // Weeks with no working overlap are never emitted -- the table only carries real dollars.

    #"Add Week Spread" = Table.AddColumn(
    #"Add Total WD",
    "spread",
     each
     let
      dealStart = [start_date],
      dealEnd   = [est_end_date],
      tot       = [total_wd],
      wtcv      = [weighted_tcv],
      recs =
       List.Transform(
        {0..HorizonWeeks-1},
        (i) =>
         let
          weekStart = Date.AddDays( WeekAnchor, i * 7 ),   // Monday
          friday    = Date.AddDays( weekStart, 4 ),        // Mon-Fri window end  (the COUNT)
          sunday    = Date.AddDays( weekStart, 6 ),        // week-ending label   (the FRAME)
          ovStart   = List.Max({ dealStart, weekStart }),
          ovEnd     = List.Min({ dealEnd, friday }),
          wd        = if ovEnd < ovStart then 0 else NetWorkDays( ovStart, ovEnd ),
          rev       = if wtcv = null or tot = 0 then 0 else wtcv * ( wd / tot )
         in
          [ week_end = sunday, rev = rev, wd = wd ]
       ),
      active = List.Select( recs, each [wd] > 0 )
     in
      active,
     type list
    ),

    // ==========================================================
    // EXPLODE TO LONG
    // ==========================================================

    // === Blow the list into rows (empty = deal dropped, correctly) ===
    #"Expand Weeks" = Table.ExpandListColumn( #"Add Week Spread", "spread" ),

    // === Split the record into week_end + rev (wd was only the filter key) ===
    #"Expand Fields" = Table.ExpandRecordColumn(
    #"Expand Weeks",
    "spread",
    { "week_end", "rev" },
    { "week_end", "rev" }
    ),

    // === Type ===
    #"Set Types" = Table.TransformColumnTypes(
    #"Expand Fields",
    {
     { "week_end", type date },
     { "rev", type number }
    }
    ),

    // ==========================================================
    // FINAL OUTPUT
    // ==========================================================

    // === Sort (chronological; deals grouped within a week by start) ===
    #"Sorted Rows" = Table.Sort(
    #"Set Types",
    {
     { "week_end", Order.Ascending },
     { "start_date", Order.Ascending }
    }
    )

in
    #"Sorted Rows"

//  [End of Block]
