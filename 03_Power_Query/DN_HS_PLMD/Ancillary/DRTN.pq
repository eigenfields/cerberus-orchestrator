/*
    HubSpot | Days to Close & Duration
    Author: Andrew Fields, FMVA®
    Use Case:
    Calculation of median DTC & Delivery Durations, per relationship type.
    Helps inform the qualified funnel forecast(s)
    when start / end dates are not present in the CRM.
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

    Source = Pipeline_Overview,  //  <--- live query ref ---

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
     "lead_source",
     "practice",
     "sub_practice",
     "contract_type",
     "scope",
     "stage",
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

    // ==========================================================
    // WON POPULATION  (delivered work only)
    // ==========================================================
    // Durations are measured off deals that were delivered -- Won only.
    // relationship_type is the group key, so a blank one can't form a bucket.
    // Guard BOTH null and "" -- "" is not null in M.
    #"Filter By Won" = Table.SelectRows(
    #"Drop Immaterial Cols",
     each
     ([status] = "Won")
     and ([relationship_type] <> null)
     and ([relationship_type] <> "")
    ),

    // --- Drop Status Col ---
    #"Drop Status Col" = Table.RemoveColumns(
    #"Filter By Won",
     {"status"}  //  <--- dropped after filter ---
    ),

    // ==========================================================
    // MEDIAN DTC & DRTN  (per relationship type)
    // ==========================================================
    // Median, not mean -- durations are log-normal / right-skewed, so a stray
    // multi-year retainer would drag a mean up and over-estimate every end date.
    // Each median runs on its OWN valid sample (non-null, > 0), so a deal missing
    // one metric still counts toward the other; the > 0 filter also strips
    // same-day / garbage rows. n_ cols = sample size.
    #"Group By Type" = Table.Group(
    #"Drop Status Col",
    {"relationship_type"},
    {
     {"med_dtc",  each List.Median(List.Select([days_to_close], (x) => x <> null and x > 0)), type number},
     {"med_drtn", each List.Median(List.Select([drtn],          (x) => x <> null and x > 0)), type number},
     {"n_dtc",    each List.Count (List.Select([days_to_close], (x) => x <> null and x > 0)), Int64.Type},
     {"n_drtn",   each List.Count (List.Select([drtn],          (x) => x <> null and x > 0)), Int64.Type}
    }
    ),

    // ==========================================================
    // FINAL OUTPUT  (relationship_type | med_dtc | med_drtn)
    // ==========================================================
    // n_dtc / n_drtn sit on the right as a sample-size cross-check.
    #"Final Column Order" = Table.SelectColumns(
    #"Group By Type",
    {"relationship_type", "med_dtc", "med_drtn", "n_dtc", "n_drtn"}
    )

in
    #"Final Column Order"

//  [End of Block]
