/*
    HubSpot | Pipeline_Overview
    Created by: Andrew Fields, FMVA®
    Use Case:
    Complete Opportunity Universe Dimension
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = hs_opp,  //  <--- source data table reference ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // --- Clean Scopes ---
    #"Clean Scopes" = Table.TransformColumns(
    Source,
     {{"scope", each Text.BeforeDelimiter(_, ","), type text}}
    ),

    // ==========================================================
    // PRACTICE RESOLUTION
    // ==========================================================
    // HubSpot `practice` is a multi-select with no reliable order, so we can't just
    // read the first tag. Three real practices exist -- Consulting,
    // Engineering, Managed Services -- plus two sub-practices that each roll up into a
    // parent: Growth -> Engineering, Platform -> Consulting.
    //
    //   practice      The single real practice the deal belongs to. When a deal spans
    //                 two real practices, the one with the larger share of allocated
    //                 value (the PV $ columns) wins. A sub-practice never wins on its
    //                 own -- its dollars count toward its parent. If nothing is
    //                 allocated yet (or it is an exact tie) the value is "Unallocated",
    //                 which resolves once PV is entered.
    //   sub_practice  Growth / Platform when tagged, so sub-practice
    //                 revenue can be broken out. Always one value (no deal tags both).
    //
    // The raw multi-select is kept as `hs_practice` for audit.

    // --- keep the raw multi-select, label it as the HubSpot source ---
    #"Rename hs_practice" = Table.RenameColumns(
    #"Clean Scopes",
    {{"practice", "hs_practice"}}
    ),

    // --- sub_practice: the Growth / Platform tag ---
    #"Add Sub-Practice" = Table.AddColumn(
    #"Rename hs_practice",
    "sub_practice",
     each
     let
       tags = if [hs_practice] = null or [hs_practice] = "" then {}
              else List.Transform(Text.Split([hs_practice], ";"), Text.Trim),
       subs = List.Select(tags, (t) => List.Contains({"Growth", "Platform"}, t))
     in
       if List.IsEmpty(subs) then null else Text.Combine(subs, ";"),
     type text
    ),

    // --- practice: the primary real practice (built as practice_primary, renamed below) ---
    #"Add Primary Practice" = Table.AddColumn(
    #"Add Sub-Practice",
    "practice_primary",
     each
     let
       n          = (x) => if x = null then 0 else x,   // treat null $ as 0
       tags       = if [hs_practice] = null or [hs_practice] = "" then {}
                    else List.Transform(Text.Split([hs_practice], ";"), Text.Trim),
       // which real practices are in play (Growth counts as Engineering, Platform as Consulting)
       contenders = List.Select(
                      {"Consulting", "Engineering", "Managed Services"},
                      (c) =>
                        if c = "Consulting"
                          then List.ContainsAny(tags, {"Consulting", "Platform"})
                        else if c = "Engineering"
                          then List.ContainsAny(tags, {"Engineering", "Growth"})
                        else List.Contains(tags, c)),
       consPV       = n([pv_consulting]) + n([spv_platform]),   // Platform $ -> Consulting
       engPV       = n([pv_engineering]) + n([spv_growth]),   // Growth $ -> Engineering
       msPV       = n([pv_managed]),
       result =
         if List.IsEmpty(tags) then null                            // nothing tagged
         else if List.Count(contenders) = 1 then contenders{0}      // one real practice -> it wins
         else                                                       // two+ -> larger PV $ wins
           let
             cand = List.Select(
                      {{"Consulting", consPV}, {"Engineering", engPV}, {"Managed Services", msPV}},
                      (r) => List.Contains(contenders, r{0})),
             best = List.Max(List.Transform(cand, (r) => r{1})),
             tops = List.Select(cand, (r) => r{1} = best)
           in
             if best <= 0 or List.Count(tops) > 1 then "Unallocated" // no $ or exact tie
             else tops{0}{0}
     in
       result,
     type text
    ),

    // --- rename the derived primary to the clean `practice` column ---
    #"Rename Primary" = Table.RenameColumns(
    #"Add Primary Practice",
    {{"practice_primary", "practice"}}
    ),
    
    // --- Drop hs_practice ---
    #"Drop hs_practice" = Table.RemoveColumns(
    #"Rename Primary",
     {"hs_practice"}  //  <--- dropped predecessor ---
    ),
    
    // ==========================================================
    // LOJ 0 (FX_RATES) & TCV CONVERSIONS
    // ==========================================================    
    
    // --- Nested Join 0 ---
    #"Nested Join 0" = Table.NestedJoin(
    #"Drop hs_practice", 
    {"iso"}, 
     FX_Rates,  //  <--- ancillary table ref --- 
    {"LookUp"}, 
    "FX_Rates", 
    JoinKind.LeftOuter
    ),
    
    // --- Table Expansion 0 ---
    #"Table Expansion 0" = Table.ExpandTableColumn(
    #"Nested Join 0", 
    "FX_Rates", 
    {"FX Rate"}, 
    {"FX Rate"}
    ),

    // --- FX Adjusted TCV ---
    #"FX Adjusted TCV" = Table.AddColumn(
    #"Table Expansion 0",
    "tcv_2",
     each 
     if [FX Rate] <> null 
     then [tcv] * [FX Rate] 
     else null,
     type number
    ),
    
    #"Drop hs_tcv" = Table.RemoveColumns(
    #"FX Adjusted TCV",
     {"tcv", "iso", "FX Rate"}  //  <--- dropped predecessors ---
    ),
    
    // --- Rename Adjusted TCV ---
    #"Rename Adjusted TCV" = Table.RenameColumns(
    #"Drop hs_tcv",
     {{"tcv_2", "tcv"}}
    ),
    
    // ==========================================================
    // LOJ 1 PoP & Probability Weighted TCV 
    // ==========================================================    
    
    // --- Nested Join 1 ---
    #"Nested Join 1" = Table.NestedJoin(
    #"Rename Adjusted TCV", 
    {"stage", "relationship_type"}, 
     PoP,                           //  <--- live table ref ---
    {"Stage", "Type"}, 
    "PoP", 
    JoinKind.LeftOuter
    ),
    
    // --- Table Expansion 1 ---    
    #"Table Expansion 1" = Table.ExpandTableColumn(
    #"Nested Join 1", 
    "PoP", 
    {"PoP"}, 
    {"PoP"}
    ),

    // === Probability Weighted TCV ===
    #"Probability Weighted TCV" = Table.AddColumn(
    #"Table Expansion 1",
    "weighted_tcv",
     each
     if [status] = "Won" then [tcv]
     else 
     if [status] = "Lost" or [stage] = "On Hold" then 0
     else
     if [PoP] = null then 0
     else [tcv] * [PoP],
     type number
    ),
    
    // === Drop PoP ===
    #"Drop PoP" = Table.RemoveColumns(
    #"Probability Weighted TCV",
     {"PoP"}
    ),

    // ==========================================================
    // DURATION CALCULATION
    // ==========================================================

    // === Duration ===
    #"Add DRTN" = Table.AddColumn(
    #"Drop PoP",
    "drtn",
     each
     if [status] = "Won"
     and [start_date] <> null
     and [est_end_date] <> null
     and [est_end_date] > [start_date]                 // guard: no negative / zero-day durations
     then Duration.Days([est_end_date] - [start_date])
     else null,
     type number
    ),

    // ==========================================================
    // TABLE BUFFERS & CLIENT TYPE CASTING
    // ==========================================================


    // === Won History (lookup) ===
    // One slim, buffered table of every won deal: Organization + close date. Built once and
    // held in memory so the Client Type backfill below scans it per row instead of re-reading
    // the whole query per row.
    #"Won History" = Table.Buffer(
    Table.SelectColumns(
    Table.SelectRows(
    #"Add DRTN",
     each [status] = "Won" and [organization] <> null and [organization] <> "" and [close_date] <> null
    ),
    {"organization", "close_date"}
    )
    ),

    // === Client Type ===
    // Relationship Type decides when sales filled it in. When blank: a lost deal is just lost;
    // an open or won deal is backfilled from won history -- had this organization won a deal
    // that closed BEFORE this deal was created? Existing if so, New if not (fixed at creation,
    // so the answer never flips because of a later win). Win-back comes from the label only.
    #"Added Client Type" = Table.AddColumn(
    #"Add DRTN",
    "client_type",
     each
     let
     dt = [relationship_type],
     org = [organization],
     created = [created_on],
     priorWin =
     org <> null and org <> "" and created <> null and
     Table.RowCount(
     Table.SelectRows(
     #"Won History",
     (r) => r[organization] = org and r[close_date] < created
     )
     ) > 0
     in
     if dt = "New Client" then "New"                                        //  <--- Label: New Client ---
     else
     if dt <> null and Text.StartsWith(dt, "Former Client") then "Win-back"  //  <--- Label: Former Client - Return ---
     else
     if dt <> null and Text.StartsWith(dt, "Current Client") then "Existing" //  <--- Label: Current Client - * ---
     else
     if [status] = "Lost" then "Lost"                                        //  <--- Blank label, lost deal ---
     else
     if priorWin then "Existing" else "New",                                 //  <--- Blank label, open or won: won history ---
     type text
    ),

    // ==========================================================
    // LOJ 2 (Lead Sources & Categories)
    // ==========================================================

    // === Nested Join 2 ===
    #"Merge Lead Source" = Table.NestedJoin(
    #"Added Client Type", 
    {"lead_source"}, 
     Lead_Source,     // <--- Ancillary Table Reference --- 
    {"lead_source"}, 
    "Lead_Source", 
    JoinKind.LeftOuter
    ),

    // === Table Expansion 2 ===
    #"Expand Lead Source" = Table.ExpandTableColumn(
    #"Merge Lead Source",
    "Lead_Source",
    {"category"},
    {"category"}
    ),

    // ==========================================================
    // LEAD SOURCE ARGUMENTS (BOOLEAN)
    // ==========================================================

    // === Lead Source (bucket) ===
    // The Lead Sources lookup already turned the raw value into Sales / Referral / Marketing /
    // Existing Client (null for a blank). Relationship outranks source: an existing client is
    // "Existing Client" whatever the source said; a deal that is NOT an existing client but
    // whose source says "Existing Client" was brought in by a relationship, so it is Sales.
    #"Added Lead Source" = Table.AddColumn(
    #"Expand Lead Source",
    "lead_source_bucket",
     each
     let
     ct = [client_type],
     cat = [category]
     in
     if ct = "Existing" then "Existing Client"      //  <--- Relationship outranks source ---
     else
     if cat = null then "Unattributed"              //  <--- Blank lead source ---
     else
     if cat = "Existing Client" then "Sales"        //  <--- Relationship-sourced New / Win-back / Lost deal ---
     else cat,                                      //  <--- Sales / Referral / Marketing from the lookup ---
     type text
    ),

    // === Drop Category ===
    #"Drop Category" = Table.RemoveColumns(
    #"Added Lead Source",
     {"category"}
    ),
    
    // ==========================================================
    // FINAL COLUMN ORDER
    // ==========================================================    
    
    #"Final Column Order" = Table.ReorderColumns(
    #"Drop Category",
    {
     "object", 
     "pid", 
     "finance_pid", 
     "organization", 
     "title", 
     "lead_source", 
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
     "close_qtr", 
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
     "reached_iql", 
     "reached_mql", 
     "reached_sql", 
     "reached_pitching", 
     "reached_negotiating", 
     "reached_contracting", 
     "reached_won", 
     "days_in_onhold", 
     "days_in_sql", 
     "days_in_pitching", 
     "days_in_negotiating", 
     "days_in_contracting", 
     "analytics_source", 
     "forecast_category", 
     "review_flag", 
     "client_type", 
     "lead_source_bucket"
    }
    ),
    
    // --- Sort Ascending ---
    // created_on date
    #"Sort Ascending" = Table.Sort(
    #"Final Column Order",
     {{"created_on", Order.Ascending}}
    )

in
    #"Sort Ascending"

//  [End of Block]