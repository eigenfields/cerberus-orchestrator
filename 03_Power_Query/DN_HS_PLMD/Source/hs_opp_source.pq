/*  
    HubSpot | Opportunities [Source]
    Created by: Andrew Fields, FMVA®
    Use: CRM Source Data [Master]
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Csv.Document(
    File.Contents
     ("C:\FPA\02_Cerebro\03_Source\DN_HLV_PR\crm_pipeline\hs_opp.csv"),  //  <--- SOURCE CSV ---
    [
     Delimiter=",", 
     Columns=46, 
     Encoding=65001, 
     QuoteStyle=QuoteStyle.Csv
    ]
    ),
    
    // ==========================================================
    // SCHEMA NORMALIZATION 
    // ==========================================================    

    // === PROMOTE HEADERS ===    
    #"PROMOTE HEADERS" = Table.PromoteHeaders(
    Source, 
     [PromoteAllScalars=true]
    ),
    
    //  === EXPLICIT TYPE CASTING ===
    #"EXPLICIT TYPE CASTING" = Table.TransformColumnTypes(
    #"PROMOTE HEADERS",
    {

    // -- keys ----------------------------------        
    {"object", type text}, 
    {"pid", type text}, 
    {"finance_pid", type text}, 

    // -- who/what ------------------------------ 
    {"organization", type text}, 
    {"title", type text}, 
    {"lead_source", type text}, 
    {"relationship_type", type text}, 
    {"practice", type text}, 
    {"contract_type", type text}, 
    {"scope", type text}, 
    {"stage", type text}, 
    {"status", type text}, 
    {"owner", type text}, 
    {"gtm_lead", type text}, 
    {"delivery_lead", type text}, 

    // -- dates ---------------------------------
    {"created_on", type date}, 
    {"close_date", type date}, 
    {"expected_close", type date}, 
    {"start_date", type date}, 
    {"est_end_date", type date}, 
    {"close_qtr", type text}, 

    // -- money ---------------------------------
    {"sell_rate", Currency.Type}, 
    {"est_hours", type number}, 
    {"tcv", type number}, 
    {"iso", type text}, 
    {"pv_consulting", type number}, 
    {"pv_engineering", type number}, 
    {"pv_managed", type number}, 
    {"spv_growth", type number}, 
    {"spv_platform", type number}, 

    // -- telemetry -----------------------------
    {"days_to_close", type number}, 
    {"reached_iql", Int64.Type}, 
    {"reached_mql", Int64.Type}, 
    {"reached_sql", Int64.Type}, 
    {"reached_pitching", Int64.Type}, 
    {"reached_negotiating", Int64.Type}, 
    {"reached_contracting", Int64.Type}, 
    {"reached_won", Int64.Type}, 
    {"days_in_onhold", type number}, 
    {"days_in_sql", type number}, 
    {"days_in_pitching", type number}, 
    {"days_in_negotiating", type number}, 
    {"days_in_contracting", type number}, 
    
    // -- meta ----------------------------------
    {"analytics_source", type text}, 
    {"forecast_category", type text}, 
    {"review_flag", type text}
    
    }
    )

in
    #"EXPLICIT TYPE CASTING"

//  [END OF BLOCK]