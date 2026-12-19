/*
    HubSpot | Posterior win probability by stage (PoP)
    Created by: Andrew Fields, FMVA®
    Use Case:
    Bayesian posterior probability inference
    On qualified pipeline opportunities
*/

let

    // ==========================================================
    // REPORT PARAMETERS  (Ancillary > Params table)
    // ==========================================================
    // Pooled closed window = current quarter + prior quarter.
    // Change the dates at the cell level; this query never has to be opened.
    ParamsTbl     = Params,
    Current_Start = Date.From( ParamsTbl{[Params="current_start"]}[Date] ),
    Current_End   = Date.From( ParamsTbl{[Params="current_end"]}[Date] ),
    Prior_Start   = Date.From( ParamsTbl{[Params="prior_start"]}[Date] ),
    Prior_End     = Date.From( ParamsTbl{[Params="prior_end"]}[Date] ),

    // Qualified-forward stage  ->  the reached_ flag that marks it (On Hold excluded by design)
    StageMap   = {
        {"Deal Architecture (SQL)", "reached_sql"},
        {"Pitching",                "reached_pitching"},
        {"Negotiating",             "reached_negotiating"},
        {"Contracting",             "reached_contracting"}
    },
    StageOrder = List.Transform(StageMap, each _{0}),   // funnel order, for the final sort

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = hs_opp,  //  <--- source data table reference ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // --- Drop Immaterial Cols ---
    #"Drop Immaterial Cols" = Table.RemoveColumns(
    Source,
    {
     "pid",
     "finance_pid",
     "organization",
     "title",
     "lead_source",
     "practice",
     "contract_type",
     "scope",
     "stage",
     "owner",
     "gtm_lead",
     "delivery_lead",
     "created_on",
     "expected_close",
     "start_date",
     "est_end_date",
     "close_qtr",
     "sell_rate",
     "est_hours",
     "tcv",
     "iso",
     "pv_consulting",
     "pv_engineering",
     "pv_managed",
     "spv_growth",
     "spv_platform",
     "days_to_close",
     "reached_iql",
     "reached_mql",
     "reached_won",
     "days_in_onhold",
     "days_in_sql",
     "days_in_pitching",
     "days_in_negotiating",
     "days_in_contracting",
     "analytics_source",
     "forecast_category",
     "review_flag"
    }
    ),

    // --- Filter By Deals (Object) ---
    #"Filter By Deals" = Table.SelectRows(
    #"Drop Immaterial Cols",
     each
     ([object] = "deal")
    ),

    // --- Drop Object Col ---
    #"Drop Object Col" = Table.RemoveColumns(
    #"Filter By Deals",
     {"object"}  //  <--- dropped after filter ---
    ),

    // ==========================================================
    // POOLED CLOSED WINDOW  (current + prior quarter, by close_date)
    // ==========================================================
    // close_date is populated only on CLOSED (Won/Lost) deals, so this one filter
    // also drops open deals and On Hold (which never close) -- no extra steps needed.
    #"Pooled Window" = Table.SelectRows(
    #"Drop Object Col",
     each
     [close_date] <> null
     and (
       ( [close_date] >= Current_Start and [close_date] <= Current_End )
       or
       ( [close_date] >= Prior_Start   and [close_date] <= Prior_End )
     )
    ),

    // ==========================================================
    // FUNNEL COUNTS  (Won-reached-all override)
    // ==========================================================
    // A Won deal reached every stage by definition, so it is NOT left to its
    // reached_ flags (which can be incomplete) -- every Won deal is counted into every stage.
    // A Lost deal counts toward a stage only if its reached_ flag actually fired.
    //    reached(stage)  =  all Won   +   Lost that reached the stage
    #"Reached Blocks" = Table.Combine(
    List.Transform(
     StageMap,
     (m) =>
       Table.AddColumn(
         Table.SelectRows(
           #"Pooled Window",
           each [status] = "Won" or Record.Field(_, m{1}) = 1
         ),
         "Stage", each m{0}, type text
       )
    )
    ),
    #"Flag Won" = Table.AddColumn(
    #"Reached Blocks",
    "IsWon",
     each if [status] = "Won" then 1 else 0,
     Int64.Type
    ),

    // ==========================================================
    // POSTERIOR  =  Won / Reached   (pooled over both quarters)
    // ==========================================================
    #"Group Stage + Type" = Table.Group(
    #"Flag Won",
    {"Stage", "relationship_type"},
    {
     {"Won",     each List.Sum([IsWon]), Int64.Type},
     {"Reached", each Table.RowCount(_), Int64.Type}
    }
    ),
    #"Add PoP" = Table.AddColumn(
    #"Group Stage + Type",
    "PoP",
     each if [Reached] = 0 then null else [Won] / [Reached],
     type number
    ),

    // ==========================================================
    // FINAL OUTPUT  (Stage | Type | PoP | Won | Reached)
    // ==========================================================
    // Won + Reached stay in the output, on the right, as a cross-check.
    #"Rename Type" = Table.RenameColumns(
    #"Add PoP",
     {{"relationship_type", "Type"}}
    ),
    #"Add Stage Sort" = Table.AddColumn(
    #"Rename Type",
    "StageSort",
     each List.PositionOf(StageOrder, [Stage]),
     Int64.Type
    ),
    #"Sort Rows" = Table.Sort(
    #"Add Stage Sort",
    {
     {"Type", Order.Ascending},
     {"StageSort", Order.Ascending}
    }
    ),
    #"Final Column Order" = Table.SelectColumns(
    #"Sort Rows",
    {"Stage", "Type", "PoP", "Won", "Reached"}
    )

in
    #"Final Column Order"

//  [End of Block]