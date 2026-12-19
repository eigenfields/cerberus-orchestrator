/*  
    HubSpot | Qualified_Pipeline
    Author: Andrew Fields, FMVA®
    Purpose: Staging Layer 
    Use Case:
    Schema filtering for forecasting 
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Pipeline_Overview,  //  <--- live table ref ---

    // ==========================================================
    // SCHEMA CLEANING 
    // ==========================================================

    // --- Drop Unqualified Funnel ---
    #"Drop Unqualified Funnel" = Table.SelectRows(
    Source, 
     each 
     ([object] = "deal") 
     and 
     ([stage] <> "On Hold")
    ),
    
    // --- Drop Immaterial Cols ---
    #"Drop Immaterial Cols" = Table.RemoveColumns(
    #"Drop Unqualified Funnel",
    {
     "object", 
     "lead_source", 
     "close_qtr", 
     "reached_iql", 
     "reached_mql", 
     "reached_sql", 
     "reached_pitching", 
     "reached_negotiating", 
     "reached_contracting", 
     "reached_won", 
     "days_in_onhold", 
     "analytics_source", 
     "forecast_category"
    }
    ),

    // ==========================================================
    // LOJ 0 - TENTATIVE DEALS
    // ==========================================================
    
    // --- Nested Join 0 ---
    #"Nested Join 0" = Table.NestedJoin(
    #"Drop Immaterial Cols", 
    {"finance_pid"}, 
     Tentative_Deals,  // <--- Ancillary Table Reference ---
    {"PID"}, 
    "Tentative_Deals", 
    JoinKind.LeftOuter
    ),
    
    // --- Table Expansion 0 ---
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0", 
    "Tentative_Deals", 
    {"Status"}, 
    {"ns_status"}
    ),

    // ==========================================================
    // STATUS UNIFICATION
    // ==========================================================

    // --- Unify Status ---
    #"Unify Status" = Table.AddColumn(
    #"Table Expansion 0",
    "status_2",
    each
    if [ns_status] <> null then [ns_status]
    else [status],
    type text
    ),

    // --- Drop Status Predecessors ---
    #"Drop Status Predecessors" = Table.RemoveColumns(
    #"Unify Status",
     {"status", "ns_status"}  //  <--- dropped predecessors ---
    ),
    
    // --- Rename Unified Status ---
    #"Rename Unified Status" = Table.RenameColumns(
    #"Drop Status Predecessors",
     {{"status_2", "status"}}
    ),
    
    // ==========================================================
    // QUALIFIED FUNNEL DIMENSION
    // ==========================================================    
    
    // --- Qualified Funnel Dim ---
    #"Qualified Funnel Dim" = Table.SelectRows(
    #"Rename Unified Status", 
     each 
     ([status] = "Open" or [status] = "Tentative")  //  <--- open & tentative only ---
    ),
    
    // ==========================================================
    // LOJ 1 - MEDIAN DURATIONS
    // ==========================================================    
    // Rule is: use the best real date you have
    // Only reach for a median guess when you have no real date at all. 
    // The median is a last resort, not the default.

    // --- Nested Join 1 ---
    #"Nested Join 1" = Table.NestedJoin(
    #"Qualified Funnel Dim", 
    {"relationship_type"}, 
     DRTN,                 // <--- Ancillary Table Reference ---
    {"relationship_type"}, 
    "DRTN.1", 
    JoinKind.LeftOuter
    ),

    // --- Table Expansion 1 ---
    #"Table Expansion 1" = Table.ExpandTableColumn(
    #"Nested Join 1", 
    "DRTN.1", 
    {"med_drtn"}, 
    {"med_drtn"}
    ),
    
    // --- Drop Duration Predecessor ---
    #"Drop Duration Predecessor" = Table.RemoveColumns(
    #"Table Expansion 1",
     {"drtn"}           //  <--- dropped predecessor ---
    ),
    
    // --- Rename Med Duration ---
    #"Rename Med Duration" = Table.RenameColumns(
    #"Drop Duration Predecessor",
     {{"med_drtn", "drtn"}}
    ),
    
    // --- Explicit Integer ---
    // Reason: type date can only process whole numbers
    
    #"Explicit Integer" = Table.TransformColumnTypes(
    #"Rename Med Duration",
     {{"drtn", Int64.Type}}
    ),

    // ==========================================================
    // DATE NORMALIZATION
    // ==========================================================  

    // --- Normalize Start Dates ---
    #"Normalize Start Dates" = Table.AddColumn(
    #"Explicit Integer",
    "norm_start",
     each
     if [start_date] <> null then [start_date]
     else
     if [expected_close] <> null then [expected_close]
     else Date.AddDays([created_on], [days_to_close]),
     type date
    ),

    // --- Normalize End Dates ---
    #"Normalize End Dates" = Table.AddColumn(
    #"Normalize Start Dates",
    "Est. End Date",
     each
     if [est_end_date] <> null and [est_end_date] > [norm_start] then [est_end_date]
     else Date.AddDays([norm_start], [drtn]),
     type date
    ),
    
    // --- Drop Predecessor Dates ---
    #"Drop Predecessor Dates" = Table.RemoveColumns(
    #"Normalize End Dates",
     {"start_date", "est_end_date"}  //  <--- dropped predecessors ---
    ),

    // --- Rename Normalized Dates ---
    #"Rename Normalized Dates" = Table.RenameColumns(
    #"Drop Predecessor Dates",
    {
     {"norm_start", "start_date"}, 
     {"Est. End Date", "est_end_date"}
    }
    ),

    // ==========================================================
    // FINAL COLUMN ORDER
    // ==========================================================  

    // --- Final Column Order ---
    #"Final Column Order" = Table.ReorderColumns(
    #"Rename Normalized Dates",
    {
     "pid", 
     "finance_pid", 
     "organization", 
     "title", 
     "relationship_type", 
     "practice", 
     "sub_practice", 
     "contract_type", 
     "scope", 
     "stage",
     "status",      
     "owner", 
     "gtm_lead", 
     "delivery_lead", 
     "created_on", 
     "close_date", 
     "expected_close", 
     "start_date", 
     "est_end_date", 
     "sell_rate", 
     "est_hours", 
     "tcv", 
     "weighted_tcv", 
     "pv_consulting", 
     "pv_engineering", 
     "pv_managed", 
     "spv_growth", 
     "spv_platform", 
     "days_to_close", 
     "drtn", 
     "days_in_sql", 
     "days_in_pitching", 
     "days_in_negotiating", 
     "days_in_contracting", 
     "review_flag", 
     "client_type", 
     "lead_source_bucket"
    }
    )

in
    #"Final Column Order"

//  [End of Block]