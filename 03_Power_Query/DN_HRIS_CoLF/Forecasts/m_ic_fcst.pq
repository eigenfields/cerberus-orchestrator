/*  
    m_ic_fcst | Individual Contractor Forecast
     Created by: Andrew Fields, FMVA®
     Purpose: Cost of Labor Modeling
     Use: Contractor Forecasting
     Source: HLV_PR_IC_Labor + EMP_DTL (DEEL HRIS)

    KEY STEPS:
     + Apply Plug             - IC_Plug GL reconciliation lift on IC_CoL_FCST
     + Spread Across Months   - List.Accumulate, param-driven (Horizon_Start / Horizon_Months)
     + Collapse To Contractor - EID x Month grain → one row per contractor + month columns
*/

let

    // ==========================================================
    // REPORT PARAMETERS
    // ==========================================================

     ParamsTbl      = Params,                                               //  <--- LIVE TABLE REFERENCE ---

    // LIVE PARAMETERS

     Horizon_Start  = Date.From(ParamsTbl{[Params="horizon_start"]}[Date]),     //  <--- FORECAST START ---
     
     Horizon_Months = ParamsTbl{[Params="horizon_months"]}[Figure],              //  <--- MONTHS SPAN ---
     
     IC_Plug        = ParamsTbl{[Params="ic_plug"]}[Figure],                     //  <--- PLUG (INCREASE/DECREASE) ---

    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = HLV_PR_IC_Labor,  //  <--- DIRECT CSV REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    Source, 
     [PromoteAllScalars=true]
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Promote Headers",
    {
     {"EID", type number},  //  <--- TYPE MUST MATCH EMP_DTL ---
     {"Asset", type text},
     {"Labor Cost", type number},
     {"ISO", type text},
     {"Type", type text},
     {"Hours", type number},
     {"Date", type date}
    }
    ),

    // === Normalize Dates (First of Month) ===
    #"Normalize Dates" = Table.TransformColumns(
    #"Explicit Type Casting", 
     {{"Date", Date.StartOfMonth, type date}}
    ),

    // === Rename Predecessor Date ===
    #"Rename Predecessor Date" = Table.RenameColumns(
    #"Normalize Dates", 
     {{"Date", "Month"}}
    ),

    // ==========================================================
    // QUERY FOLD 0 (GROUP BY)
    // ==========================================================

    // === Query Fold 0 ===
    #"Query Fold 0" = Table.Group(
    #"Rename Predecessor Date",
    
    // GROUPING CRITERIA
    {"EID", "Asset", "Month"},
    
    // COLUMN OPERATIONS
    {
     {"Labor Cost", each List.First([Labor Cost]), type nullable number},
     {"ISO", each List.First([ISO]), type nullable text},
     {"Ttl Hrs", each List.Sum([Hours]), type number}       //  <--- SUMMED DIRECTLY ---
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 0 (IC_FCST → EMP_DTL)
    // ==========================================================

    // === Nested Join 0 (LOJ) ===
    #"Nested Join 0" = Table.NestedJoin(
    #"Query Fold 0", 
     {"EID"},             //  <--- PRIMARY JOIN KEY ---
     EMP_DTL,             //  <--- DAG NODE TABLE --- 
     {"Worker ID"},       //  <--- SECONDARY JOIN KEY ---
     "EMP_DTL", 
     JoinKind.LeftOuter
    ),

    // === Table Expansion 0 ===
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0",
    "EMP_DTL",       //  <--- HRIS SoT TABLE ---
    {
     "Person Status", 
     "Contract Group Name", 
     "Contract Country Code", 
     "Legal Entity Name",
     "Job Title", 
     "Department Level 1", 
     "Department Level 2", 
     "Department Level 3",
     "Pay Scale", 
     "ISO", 
     "Pay Rate",
     "Worker Type", 
     "Worker Start Date", 
     "Worker Last Day of Work (UTC)"
    },
    {
     "Person Status", 
     "Contract Group Name", 
     "Contract Country Code", 
     "Legal Entity Name",
     "Job Title", 
     "Department Level 1", 
     "Department Level 2", 
     "Department Level 3",
     "Pay Scale", 
     "ISO.1",      //  <--- SoT ISO --- 
     "Pay Rate",
     "Worker Type", 
     "Worker Start Date", 
     "Worker Last Day of Work (UTC)"
    }
    ),

    // === Coerce Dim Dates ===
    #"Coerce Dim Dates" = Table.TransformColumnTypes(
    #"Table Expansion 0",
    {
     {"Worker Start Date", type date}, 
     {"Worker Last Day of Work (UTC)", type date}
    }
    ),

    // ==========================================================
    // RATE + SCALE + ISO UNIFICATION (DEEL → NS FALLBACK)
    // ==========================================================

    // === Unify ISOs ===
    #"Unify ISOs" = Table.AddColumn(
    #"Coerce Dim Dates", 
    "ISO.2", 
     each 
     if [ISO.1] <> null then [ISO.1] 
     else [ISO], 
     type text
    ),

    // === Unify Pay Rates ===
    #"Unify Pay Rates" = Table.AddColumn(
    #"Unify ISOs", 
    "Pay Rate.2", 
     each 
     if [Pay Rate] <> null then [Pay Rate] 
     else [Labor Cost], 
     type number
    ),

    // === Unify Pay Scale ===
    #"Unify Pay Scale" = Table.AddColumn(
    #"Unify Pay Rates", 
    "Pay Scale.2", 
     each 
     if [Pay Scale] = null then "Hour" 
     else [Pay Scale], 
     type text
    ),

    // === Drop Rate & ISO Predecessors ===
    #"Drop Rate & ISO Predecessors" = Table.RemoveColumns(
    #"Unify Pay Scale",
    {
     "Pay Scale",      //  <--- DROPPED PREDECESSOR --- 
     "ISO.1",          //  <--- DROPPED PREDECESSOR ---
     "Pay Rate",       //  <--- DROPPED PREDECESSOR --- 
     "ISO",            //  <--- DROPPED PREDECESSOR ---
     "Labor Cost"      //  <--- DROPPED PREDECESSOR ---
    }
    ),

    // ==========================================================
    // LEFT OUTER JOIN 1 (IC_FCST → FX_RATES)
    // ==========================================================

    // === Nested Join 1 (LOJ) ===
    #"Nested Join 1" = Table.NestedJoin(
    #"Drop Rate & ISO Predecessors", 
     {"ISO.2"},                       //  <--- PRIMARY JOIN KEY --- 
     FX_Rates,                        //  <--- LIVE SPOT RATES TABLE --- 
     {"LookUp"},                  //  <--- SECONDARY JOIN KEY --- 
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

    // === Convert Pay Rates to USD ===
    #"Convert Pay Rates" = Table.AddColumn(
    #"Table Expansion 1", 
    "Pay Rate USD",
     each 
     if ([Pay Rate.2]) <> null and ([FX Rate]) <> null then [Pay Rate.2] * [FX Rate] 
     else null, 
     type number
    ),

    // === Drop Conversion Predecessors ===
    #"Drop Conversion Predecessors" = Table.RemoveColumns(
    #"Convert Pay Rates", 
    {
     "ISO.2",         //  <--- DROPPED PREDECESSOR ---
     "Pay Rate.2",    //  <--- DROPPED PREDECESSOR --- 
     "FX Rate"        //  <--- DROPPED PREDECESSOR ---
    }
    ),

    // === Rename Pay Scale.2 ===
    #"Rename Pay Scale.2" = Table.RenameColumns(
    #"Drop Conversion Predecessors", 
     {{"Pay Scale.2", "Pay Scale"}}
    ),

    // ==========================================================
    // EID ALLOCATION COUNT (PRECOMPUTED → SCANS IN FIXED RATE)
    // ==========================================================

    // === EID Allocation Count ===
    #"EID Allocation Count" = Table.Buffer(
    Table.Group(
    #"Rename Pay Scale.2", 
     {"EID"}, 
     {{"EID_Alloc_Count", each Table.RowCount(_), Int64.Type}}
    )
    ),

    // === Join EID Count ===
    #"Join EID Count" = Table.NestedJoin(
    #"Rename Pay Scale.2", 
     {"EID"}, 
     #"EID Allocation Count", 
     {"EID"}, 
     "EIDCNT", 
     JoinKind.LeftOuter
    ),

    // === Expand EID Count ===
    #"Expand EID Count" = Table.ExpandTableColumn(
    #"Join EID Count", 
     "EIDCNT", 
     {"EID_Alloc_Count"}, 
     {"EID_Alloc_Count"}
    ),

    // ==========================================================
    // FORECASTING BY PAY SCALE (HEURISTICS)
    // ==========================================================

    #"Pay Scale Forecasting" = Table.AddColumn(
    #"Expand EID Count",
    "IC_CoL_FCST",
     each
     if [Pay Scale] = "Monthly" then [Pay Rate USD]                         //  <--- FIXED MONTHLY RATE ---
     else 
     if [Pay Scale] = "Hour" then [Pay Rate USD] * [Ttl Hrs]                //  <--- RATE X TTL HOURS ---
     else 
     if [Pay Scale] = "Day" then ([Ttl Hrs] / 8) * [Pay Rate USD]           //  <--- (HOURS/8) * RATE ---
     else 
     if [Pay Scale] = "Fixed Rate" then [Pay Rate USD] / [EID_Alloc_Count]  //  <--- CONTRACT TTL / # ALLOCATION-MONTHS (precomputed) ---
     else null,
     type number
    ),

    // ==========================================================
    // PLUG ADJUSTMENT (GL RECONCILIATION LIFT)
    // ==========================================================

    // === Apply IC_Plug (x [1 + % Lift]) ===
    #"Apply Plug" = Table.TransformColumns(
    #"Pay Scale Forecasting",
     {{"IC_CoL_FCST", each _ * (1 + IC_Plug), type number}}  //  <--- LIFTS EVERY PAY SCALE UNIFORMLY ---
    ),

    // === Drop Forecast Helper ===
    #"Drop Forecast Helper" = Table.RemoveColumns(
    #"Apply Plug", 
     {"EID_Alloc_Count"}
    ),

    // === Buffer Before Spread ===
    #"Buffer For Spread" = Table.Buffer
    (#"Drop Forecast Helper"),

    // ==========================================================
    // MONTH COLUMN GENERATION (LIST.ACCUMULATE)
    // ==========================================================

     MonAbbr = {"Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"},

    // === Month Column Name Helper (SINGLE SOURCE OF TRUTH) ===
     MonthColName = (i) =>
      let
       d = Date.StartOfMonth(Date.AddMonths(Horizon_Start, i))
      in
       MonAbbr{Date.Month(d) - 1} & "_" & Text.From(Date.Year(d)),

    // === Month Column Names (Param-Driven Horizon) ===
     MonthCols = List.Transform(
      {0 .. Number.From(Horizon_Months) - 1}, 
      MonthColName
     ),

    // === Spread Forecast Into Its Month Column ===
    #"Spread Across Months" = List.Accumulate(
     {0 .. Number.From(Horizon_Months) - 1},
     #"Buffer For Spread",                                              //  <--- BUFFERED SEED ---
     (Prior, i) =>
     let
      MonthStart = Date.StartOfMonth(Date.AddMonths(Horizon_Start, i)),
      ColName    = MonthColName(i),                                     //  <--- DERIVED FROM HELPER (No Drift) ---
      Pushed     = Table.AddColumn(Prior, ColName, each if [Month] = MonthStart then [IC_CoL_FCST] else 0, type number)
     in
      Pushed
    ),

    // ==========================================================
    // COLLAPSE TO CONTRACTOR GRAIN (EID x Month → One Row Per)
    // ==========================================================

    #"Collapse To Contractor" = Table.Group(
    #"Spread Across Months",
    {"EID", "Asset"},
     List.Combine(
    {
    // CARRY-THROUGH DIMS (CONSTANT PER CONTRACTOR)
    {
     {"Entity",       each List.First([Legal Entity Name]),     type text},
     {"Group",        each List.First([Contract Group Name]),     type text},
     {"Status",       each List.First([Person Status]),         type text},
     {"Type",         each List.First([Worker Type]),           type text},
     {"Start_Date",   each List.First([Worker Start Date]),     type date},
     {"Term_Date",    each List.First([#"Worker Last Day of Work (UTC)"]),      type date},
     {"Title",        each List.First([Job Title]),             type text},
     {"GEO",          each List.First([Contract Country Code]), type text},
     {"Practice",     each List.First([Department Level 1]),    type text},
     {"Dept",         each List.First([Department Level 3]),    type text},
     {"Disc",         each List.First([Department Level 2]),    type text},
     {"Pay Rate USD", each List.First([Pay Rate USD]),          type number},
     {"Pay Scale",    each List.First([Pay Scale]),             type text}
    },
    // SUM EACH MONTH COLUMN ACROSS THE CONTRACTOR'S ROWS
     List.Transform(MonthCols, (Col) => {Col, each List.Sum(Table.Column(_, Col)), type number})
    }
    )
    ),


    // ==========================================================
    // FINAL COLUMN ORDER (DIMS → MONTHS)
    // ==========================================================

    #"Final Column Order" = Table.ReorderColumns(
    #"Collapse To Contractor",
    List.Combine(
    {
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
     "Pay Scale"
    },               //  <--- DIMS (FTE-Uniform Order) ---
     MonthCols       //  <--- MONTH COLUMNS ---
    }
    )
    )

in
    #"Final Column Order"

//  [END OF BLOCK]