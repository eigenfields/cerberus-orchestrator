/*  
    NetSuite | Weekly Revenue Forecast  (LONG)
    Author: Andrew Fields, FMVA®
    Purpose: ETL Protocol
    Use Case:
      Weekly Revenue Forecasting -- calendar-clip working-day spread of the
      MONTHLY forecast (m_rev_fcst) into Sunday-ending weeks.
    Grain: PID x Week  (LONG -- one row per PID x active week)

    Method:
      Each monthly FCST_REV is distributed across the weeks that overlap its
      CALENDAR month, weighted by the working days (Mon-Fri minus holidays) that
      fall INSIDE that month. Every in-month working day lands in exactly one
      week, so the weights sum to 1 per calendar month and the weekly dollars
      reconcile to the monthly forecast to the penny.
*/

let

    // ==========================================================
    // WORKING-DAY ENGINE  (NETWORKDAYS via the holiday calendar)
    // ==========================================================
    // Revenue earns on WORKING days only (Mon-Fri minus holidays), never on a
    // weekend -- same engine as the pipeline w_backlog_fcst, so the two weeklies
    // sit on the same Sunday grid in the weekly reporting.
    //
    // FRAME vs COUNT -- two different things, both right:
    //   * The week FRAME is Mon-Sun, labelled by its SUNDAY (weekly-reporting aligned).
    //   * The COUNT inside each week is Mon-Fri only.

    // === Holiday list (buffered once -> hol_cal read a single time) ===
    Holidays = List.Buffer( List.Transform( hol_cal[h_date], Date.From ) ),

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

    Source = m_rev_fcst,  //  <--- monthly revenue forecast (PID x REV_MONTH) ---

    // ==========================================================
    // SCHEMA CLEANING
    // ==========================================================

    // === Keep Revenue Rows (drop null / zero FCST_REV; the weekly only carries real dollars) ===
    #"Keep Revenue Rows" = Table.SelectRows(
    Source,
     each [FCST_REV] <> null and [FCST_REV] <> 0
    ),

    // === Select Weekly Cols ===
    // Carry the sliceable dims + FCST_TYPE + REV_MONTH (tie-back key). Monthly-only
    // aggregates (HRS, RATE, TCV, Ttl_Rev_Rec, ARPM, ...) are meaningless per-week -> dropped.
    #"Select Weekly Cols" = Table.SelectColumns(
    #"Keep Revenue Rows",
    {
     "PID",
     "CLIENT",
     "PROJECT",
     "CONTRACT",
     "STATUS",
     "PRACTICE",
     "DEPT",
     "DISC",
     "FCST_TYPE",
     "REV_MONTH",
     "FCST_REV"
    }
    ),

    // ==========================================================
    // WORKING-DAY DENOMINATOR  (per calendar month, computed once per row)
    // ==========================================================

    // === Add Month WD ===
    #"Add Month WD" = Table.AddColumn(
    #"Select Weekly Cols",
    "month_wd",
     each NetWorkDays(
            Date.From( Date.StartOfMonth([REV_MONTH]) ),
            Date.From( Date.EndOfMonth([REV_MONTH]) )
          ),
     Int64.Type
    ),

    // ==========================================================
    // WEEKLY SPREAD -> LONG  (one record per PID x ACTIVE week)
    // ==========================================================
    // Walk the Sunday-ending weeks overlapping the calendar month. For each week,
    // count only its Mon-Fri working days that fall INSIDE the month (clip to
    // [mStart, mEnd]); weight the month's FCST_REV by that share. Weeks with no
    // in-month working days are dropped (the table only carries real dollars).

    #"Add Week Spread" = Table.AddColumn(
    #"Add Month WD",
    "spread",
     each
     let
      mStart   = Date.From( Date.StartOfMonth([REV_MONTH]) ),
      mEnd     = Date.From( Date.EndOfMonth([REV_MONTH]) ),
      fcst     = [FCST_REV],
      tot      = [month_wd],
      firstSun = Date.From( Date.EndOfWeek( mStart, Day.Monday ) ),   // Sunday of the week holding the 1st
      lastSun  = Date.From( Date.EndOfWeek( mEnd,   Day.Monday ) ),   // Sunday of the week holding month-end
      nWeeks   = Number.IntegerDivide( Duration.Days( lastSun - firstSun ), 7 ) + 1,
      recs =
       List.Transform(
        {0..nWeeks-1},
        (i) =>
         let
          sunday  = Date.AddDays( firstSun, i * 7 ),   // week-ending label (FRAME)
          monday  = Date.AddDays( sunday, -6 ),        // week start
          friday  = Date.AddDays( sunday, -2 ),        // Mon-Fri window end (COUNT)
          ovStart = List.Max({ monday, mStart }),      // clip to the calendar month
          ovEnd   = List.Min({ friday, mEnd }),
          wd      = if ovEnd < ovStart then 0 else NetWorkDays( ovStart, ovEnd ),
          rev     = if tot = 0 then 0 else fcst * ( wd / tot )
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

    // === Blow the list into rows ===
    #"Expand Weeks" = Table.ExpandListColumn(
    #"Add Week Spread",
    "spread"
    ),

    // === Split the record into week_end + rev (wd was only the active-week filter key) ===
    #"Expand Fields" = Table.ExpandRecordColumn(
    #"Expand Weeks",
    "spread",
    { "week_end", "rev" },
    { "week_end", "rev" }
    ),

    // === Drop Predecessors (monthly denominator + monthly FCST_REV not needed at weekly grain) ===
    #"Drop Predecessors" = Table.RemoveColumns(
    #"Expand Fields",
    {
     "month_wd",
     "FCST_REV"
    }
    ),

    // === Type ===
    #"Set Types" = Table.TransformColumnTypes(
    #"Drop Predecessors",
    {
     { "week_end", type date },
     { "rev", type number }
    }
    ),

    // ==========================================================
    // FINAL OUTPUT
    // ==========================================================

    // === Final Column Order (dims -> REV_MONTH tie-back -> week_end + rev) ===
    #"Final Column Order" = Table.ReorderColumns(
    #"Set Types",
    {
     "PID",
     "CLIENT",
     "PROJECT",
     "CONTRACT",
     "STATUS",
     "PRACTICE",
     "DEPT",
     "DISC",
     "FCST_TYPE",
     "REV_MONTH",
     "week_end",
     "rev"
    }
    ),

    // === Sort (chronological; PIDs grouped within a week) ===
    #"Sorted Rows" = Table.Sort(
    #"Final Column Order",
    {
     { "week_end", Order.Ascending },
     { "PID", Order.Ascending }
    }
    )

in
    #"Sorted Rows"

//  [End of Block]