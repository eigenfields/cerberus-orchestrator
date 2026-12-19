/*  
    HubSpot | Lead Sources
    Created by: Andrew Fields, FMVA®
    Purpose: Classification List
*/

let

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
     "object", 
     "pid", 
     "finance_pid", 
     "organization", 
     "title", 
     "relationship_type", 
     "practice", 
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
     "iso", 
     "pv_consulting", 
     "pv_engineering", 
     "pv_managed", 
     "spv_growth", 
     "spv_platform", 
     "days_to_close", 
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
     "forecast_category", "review_flag"
    }
    ),

    // --- Remove Dupes ---
    #"Remove Dupes" = Table.Distinct(
    #"Drop Immaterial Cols"
    ),

    // ==========================================================
    // LEAD SOURCE ARGUMENTS (BOOLEANS)
    // ==========================================================

    // === Categories === 
    #"Categories" = Table.AddColumn(
    #"Remove Dupes",
    "category",
     each
     let
     ls = [lead_source]
     in
     if ls = null or ls = "" then null                        //  <--- Blank lead source stays null ---
     else
     if ls = "Existing Client" or ls = "Referral" then ls     //  <--- Existing Clients & Referrals (pass through) ---
     else
     if ls = "Outbound" or ls = "Event" then "Sales"          //  <--- Sales ---
     else "Marketing",                                        //  <--- Everything Else ---
     type text
    )

in
    #"Categories"

//  [End of Block]