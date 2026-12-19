/*  
    DEEL (HRIS) | FTE Forecast | m_fte_fcst
    Created by: Andrew Fields, FMVA®
    Purpose: Cost of Labor Modeling
    Use: FTE Forecasting
    Source: HLV_PR_RSTR → EMP_DTL → NS_EXCL_LIST

    PERF:  - Unused cols dropped at the earliest safe point (less to carry through the spread)
           - Start/Term dates coerced to `date` ONCE (no per-cell Date.From in the loop)
           - HolList buffered (hol_cal pulled once)
           - Table.Buffer before the spread => WORKDAYS runs ~1x/row, not once per month column
*/

let

    // ==========================================================
    // REPORT PARAMETERS
    // ==========================================================

     ParamsTbl          = Params,                                             //  <--- LIVE TABLE REFERENCE ---

     Base_Hrs           = ParamsTbl{[Params="base_hrs"]}[Figure],                  //  <--- HOURLY → MONTHLY (173.33) ---
     
     Annual_Divisor     = ParamsTbl{[Params="annual_divisor"]}[Figure],            //  <--- ANNUAL → MONTHLY (12) ---
     
     Default_Multiplier = ParamsTbl{[Params="default_multiplier"]}[Figure],        //  <--- NON-US FALLBACK BURDEN ---
     
     Horizon_Start      = Date.From(ParamsTbl{[Params="horizon_start"]}[Date]),   //  <--- SPREAD WINDOW START ---
     
     Horizon_Months     = ParamsTbl{[Params="horizon_months"]}[Figure],            //  <--- SPREAD WINDOW LENGTH (MONTHS) ---

    // ==========================================================
    // HELPERS (Buffered Holiday List + Workday Counter)
    // ==========================================================

    // === Holiday List (Buffered: Pulled From hol_cal Once) ===
     HolList = List.Buffer(
     List.Transform(hol_cal[h_date], each Date.From(_))
    ),

    // === WORKDAYS(d1,d2) ===  
    // Weekdays In [d1,d2] Inclusive, MINUS Federal Holidays
     WORKDAYS = (d1 as date, d2 as date) as number =>
     if d2 < d1 then 0
     else List.Count(
     List.Select(
     List.Dates(d1, Duration.Days(d2 - d1) + 1, #duration(1,0,0,0)),
     each 
     Date.DayOfWeek(_, Day.Monday) < 5 and not List.Contains(HolList, _)
    )
    ),

    // ==========================================================
    // SOURCE (Drop Unused Cost Columns Immediately)
    // ==========================================================

     Source = EMP_DTL,  //  <--- STAGING QUERY REFERENCE ---

    // === Drop Unused Source Columns ===
    // EC USD / Gross USD are not referenced in this query 
    // Cost is rate-based; Statutory_Rates Reads EMP_DTL on its own
    // + Work Hours per Period (utilization-only; stays in EMP_DTL) and Payroll Event Type (unused by any CoL deliverable)
    // Dropping here keeps them out of every downstream step
    #"Drop Unused Source" = Table.RemoveColumns(
    Source,
    {
     "Employer Cost USD", 
     "Gross Pay USD",
     "Work Hours per Period",
     "Payroll Event Type",
     "Lifecycle Status"
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 0 (EMP_DTL → NS_EXCL_LIST)
    // ==========================================================

    // === Nested Join 0 (LOJ) ===
    #"Nested Join 0" = Table.NestedJoin(
    #"Drop Unused Source", 
     {"Worker ID"},        //  <--- PRIMARY JOIN KEY --- 
     NS_EXCL_LIST,         //  <--- NETSUITE EXCLUSION LIST ---
     {"EID"},              //  <--- SECONDARY JOIN KEY ---
     "NS_EXCL_LIST", 
     JoinKind.LeftOuter
    ),
    
    // === Table Expansion 0 ===
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0", 
     "NS_EXCL_LIST", 
     {"EID"}, 
     {"EXCL_EID"}
    ),

    // === Exclusion Flag + Filter ===
    // Drops NS Allocation Contractors
    #"Exclusion Flag" = Table.AddColumn(
    #"Table Expansion 0", 
    "Exclusion Flag", 
     each 
     if [EXCL_EID] <> null then 1 
     else 0,                                //  <--- = TRUE ---  
     type number
    ),
    
    // === Filter Out NS_ICs ===
    #"Filter Out NS_ICs" = Table.SelectRows(
    #"Exclusion Flag", 
     each 
     ([Exclusion Flag] = 0)                 //  <--- FILTER BY ---
    ),
    
    // === Drop IC Exclusion Predecessors ===
    #"Drop IC Exclusion Predecessors" = Table.RemoveColumns(
    #"Filter Out NS_ICs", 
    {
     "EXCL_EID", 
     "Exclusion Flag"
    }
    ),

    // ==========================================================
    // RATELESS PERSONNEL FLAG + FILTERING  (ICPP last used here)
    // ==========================================================

    // === Rateless Personnel Flag ===
    #"Rateless Personnel Flag" = Table.AddColumn(
    #"Drop IC Exclusion Predecessors", 
    "Rateless Flag",
     each 
     if [ICPP] = 0 and [Pay Rate] = null and [ISO] = null then 1 
     else 0, 
     type number
    ),
    
    // === Filter Out Rateless Personnel ===
    #"Filter Out Rateless Personnel" = Table.SelectRows(
    #"Rateless Personnel Flag", 
     each 
     ([Rateless Flag] = 0)
    ),

    // === Drop Rateless Flag + ICPP ===
    #"Drop Rateless + ICPP" = Table.RemoveColumns(
    #"Filter Out Rateless Personnel", 
    {
     "Rateless Flag", 
     "ICPP"
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 1 (FTE_FCST → FX_Rates) → Pay Rate USD
    // ==========================================================

    // === Nested Join 1 (LOJ) ===
    #"Nested Join 1" = Table.NestedJoin(
    #"Drop Rateless + ICPP", 
     {"ISO"},                 //  <--- PRIMARY JOIN KEY --- 
     FX_Rates,                //  <--- LIVE SPOT RATES TABLE ---
     {"LookUp"},          //  <--- SECONDARY JOIN KEY ---
     "FX_Rates", 
    JoinKind.LeftOuter
    ),
    
    // === Table Expansion 1 ===
    #"Table Expansion 1" = Table.ExpandTableColumn(
    #"Nested Join 1", 
     "FX_Rates", 
     {"FX Rate"}, 
     {"FX Rate"}
    ),
    
    // === Pay Rate Conversions ===
    #"Pay Rate Conversions" = Table.AddColumn(
    #"Table Expansion 1", 
    "Pay Rate USD",
     each 
     if [FX Rate] <> null then [Pay Rate] * [FX Rate] 
     else null, 
     type number
    ),
    
    // === Drop Conversion Predecessors ===
    #"Drop Conversion Predecessors" = Table.RemoveColumns(
    #"Pay Rate Conversions", 
    {
     "ISO", 
     "Pay Rate", 
     "FX Rate"
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 2 (FTE_FCST → Statutory_Rates → Multipliers)
    // ==========================================================

    // === Nested Join 2 (LOJ) ===
    #"Nested Join 2" = Table.NestedJoin(
    #"Drop Conversion Predecessors", 
     {"Contract Country Code"},       //  <--- PRIMARY JOIN KEY --- 
     Statutory_Rates,                 //  <--- STATUTORY RATES TABLE ---
     {"GEO"},                         //  <--- SECONDARY JOIN KEY ---
     "Statutory_Rates", 
     JoinKind.LeftOuter
    ),
    
    // === Table Expansion 2 ===
    #"Table Expansion 2" = Table.ExpandTableColumn(
    #"Nested Join 2", 
     "Statutory_Rates", 
     {"Multiplier", "Tax_Multiplier"}, 
     {"Multiplier", "Tax_Multiplier"}
    ),

    // ==========================================================
    // COST BASIS (Rate-Driven)
    // ==========================================================

    // === Base Monthly USD === 
    // Scale-Normalize The Rate To A Clean Monthly Run-Rate
    #"Base Monthly USD" = Table.AddColumn(
     #"Table Expansion 2", "Base Monthly USD",
     each
     if Text.StartsWith([Pay Scale], "Ann", Comparer.OrdinalIgnoreCase) then [Pay Rate USD] / Annual_Divisor
     else 
     if Text.StartsWith([Pay Scale], "Mon", Comparer.OrdinalIgnoreCase) then [Pay Rate USD]
     else 
     if Text.StartsWith([Pay Scale], "Hou", Comparer.OrdinalIgnoreCase) then [Pay Rate USD] * Base_Hrs
     else null,
     type number
    ),

    // === Applied Multiplier === 
    // Employee = Full · Freelancer = Tax-Only · Contractor = None
    #"Applied Multiplier" = Table.AddColumn(
    #"Base Monthly USD", "Applied Multiplier",
     each
     if List.Contains(
    {
     "PEO Employee", 
     "EOR Employee", 
     "Direct Employee Payroll", 
     "Direct Employee"
    }, 
     [Worker Type])
    
     then ([Multiplier] ?? Default_Multiplier)
     else 
     if [Worker Type] = "Person Without a Contract"
     then ([Tax_Multiplier] ?? Default_Multiplier)
     else 
     if [Worker Type] = "Contractor" then 1
     else null,
     type number
    ),

    // === Monthly Cost === 
    // Unified Full Cost; NULL = Unknown Worker Type
    #"Monthly Cost" = Table.AddColumn(
    #"Applied Multiplier", 
    "Monthly Cost",
     each 
     if [Applied Multiplier] = null then null 
     else [Base Monthly USD] * [Applied Multiplier],
     type number
    ),

    // === Drop Burden Predecessors === 
    // Multiplier / Tax_Multiplier / Applied Multiplier 
    #"Drop Burden Predecessors" = Table.RemoveColumns(
    #"Monthly Cost", 
    {
     "Multiplier", 
     "Tax_Multiplier", 
     "Applied Multiplier"
    }
    ),

    // ==========================================================
    // PRO-RATA FRACTIONS (Precomputed Once Per Person)
    // ==========================================================

    // === Coerce Dates === 
    // Datetime → Pure Date, ONCE; Kills Per-Cell Date.From Spread
    #"Coerce Dates" = Table.TransformColumnTypes(
    #"Drop Burden Predecessors",
    {
     {"Worker Start Date", type date}, 
     {"Worker Last Day of Work (UTC)", type date}
    }
    ),

    // === Hire_Frac ===  
    // Workdays (Start → End-Of-Start-Month) / Full-Month Workdays
    #"Hire Frac" = Table.AddColumn(
    #"Coerce Dates", 
     "Hire_Frac",
     each
     if [Worker Start Date] = null then 1
     else
     let full = WORKDAYS(Date.StartOfMonth([Worker Start Date]), Date.EndOfMonth([Worker Start Date]))
     in 
     if full = 0 then 1 else WORKDAYS([Worker Start Date], Date.EndOfMonth([Worker Start Date])) / full,
     type number
    ),

    // === Term_Frac ===  
    // Workdays (Start-Of-Term-Month → Last-Day) / Full-Month Workdays
    #"Term Frac" = Table.AddColumn(
    #"Hire Frac", 
    "Term_Frac",
     each
     if [#"Worker Last Day of Work (UTC)"] = null then 1
     else
     let full = WORKDAYS(Date.StartOfMonth([#"Worker Last Day of Work (UTC)"]), Date.EndOfMonth([#"Worker Last Day of Work (UTC)"]))
     in 
     if full = 0 then 0 else WORKDAYS(Date.StartOfMonth([#"Worker Last Day of Work (UTC)"]), [#"Worker Last Day of Work (UTC)"]) / full,
     type number
    ),

    // === Buffer Before Spread ===
    // Materialize The Table (Incl. The WORKDAYS-Heavy Fractions) ONCE 
    // So The Month Columns Read Stored Values Instead Of Re-Running WORKDAYS For Every Month Column.
    #"Buffer For Spread" = Table.Buffer
     (#"Term Frac"),

    // ==========================================================
    // MONTH SPREAD (List.Accumulate; One Col Per Horizon Month)
    // ==========================================================

     MonAbbr     = {"Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"},
     
     MonthStarts = List.Transform({0 .. Number.From(Horizon_Months) - 1}, each Date.StartOfMonth(Date.AddMonths(Horizon_Start, _))),
     
     MonthCols   = List.Transform(MonthStarts, each MonAbbr{Date.Month(_) - 1} & "_" & Text.From(Date.Year(_))),

    // Dates Are Pre-Coerced => No Date.From Here; Pure Date Arithmetic
    #"Month Spread" = List.Accumulate(
    MonthStarts,
     #"Buffer For Spread",
     (tbl, m) =>
     let
      fM = m,
      lM = Date.EndOfMonth(m),
      cn = MonAbbr{Date.Month(m) - 1} & "_" & Text.From(Date.Year(m))
     in
     Table.AddColumn(tbl, cn,
     each
     if [Worker Start Date] = null or [Worker Start Date] > lM then 0                  //  <--- NOT STARTED YET ---
     else 
     if [#"Worker Last Day of Work (UTC)"] <> null and [#"Worker Last Day of Work (UTC)"] < fM then 0                  //  <--- ALREADY TERMINATED ---
     else 
     if [#"Worker Last Day of Work (UTC)"] <> null and Date.StartOfMonth([Worker Start Date]) = fM and Date.StartOfMonth([#"Worker Last Day of Work (UTC)"]) = fM
     then [Monthly Cost] * ([Hire_Frac] + [Term_Frac] - 1)                             //  <--- HIRED & TERMED THIS MONTH ---
     else 
     if Date.StartOfMonth([Worker Start Date]) = fM then [Monthly Cost] * [Hire_Frac]  //  <--- HIRE MONTH ---
     else 
     if [#"Worker Last Day of Work (UTC)"] <> null and Date.StartOfMonth([#"Worker Last Day of Work (UTC)"]) = fM then [Monthly Cost] * [Term_Frac]  //  <--- TERM MONTH ---
     else [Monthly Cost],                                                                                            //  <--- FULL MONTH ---
     type number)
    ),


    // === Drop Pro-Rata Helpers === 
    // Hire_Frac / Term_Frac Last Used By The Spread
    #"Drop Frac Helpers" = Table.RemoveColumns(
    #"Month Spread", 
    {
     "Hire_Frac", 
     "Term_Frac"
    }
    ),

    // ==========================================================
    // FINAL SCHEMA (Rename + Reorder To The Shared FTE/IC Layout)
    // ==========================================================

    // === Rename Columns ===
    #"Rename Columns" = Table.RenameColumns(
     #"Drop Frac Helpers",
     {
      {"Worker ID", "EID"},
      {"Person Status", "Status"},
      {"Contract Group Name", "Group"},
      {"Worker Start Date", "Start_Date"},
      {"Worker Last Day of Work (UTC)", "Term_Date"},
      {"Legal Full Name", "Asset"},
      {"Contract Country Code", "GEO"},
      {"Legal Entity Name", "Entity"},
      {"Worker Type", "Type"},
      {"Job Title", "Title"},
      {"Department Level 1", "Practice"},
      {"Department Level 3", "Dept"},
      {"Department Level 2", "Disc"},
      {"Base Monthly USD", "Mthly_Base"},
      {"Monthly Cost", "Mthly_Burden"}
     }
    ),

    // === Reorder Columns === 
    // [Type] placed after [Status]; Forecast Cols Trail
    #"Reorder Columns" = Table.ReorderColumns(
    #"Rename Columns",
    {
     "Entity", 
     "Group", 
     "EID", 
     "Asset", 
     "Status", 
     "Type", 
     "Start_Date", 
     "Term_Date",
     "Title", 
     "GEO", 
     "Practice", 
     "Dept", 
     "Disc", 
     "Pay Rate USD", 
     "Pay Scale", 
     "Mthly_Base", 
     "Mthly_Burden"
    }
     & MonthCols
    )

in
    #"Reorder Columns"

//  [END OF BLOCK]