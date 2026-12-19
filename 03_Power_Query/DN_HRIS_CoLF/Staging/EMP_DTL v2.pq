/*  
    DEEL | Employee Detail
     Created by: Andrew Fields, FMVA®
     Purpose: CFY Employee Roster | DAG Node
     Use: Source of Truth | COL Forecasting

    NOTE:
     The Text.Select parses + column unifications are done here, in one place;
     EMP_DTL is referenced 3x downstream.
*/

let

    // ==========================================================
    // REPORT PARAMETERS
    // ==========================================================

    // === General Parameters ===

     ParamsTbl = Params,  //  <--- LIVE TABLE REFERENCE ---

    // PARAMS LIST
     Filter_Date = ParamsTbl{[Params="filter_date"]}[Date],  //  <--- CFY FILTER ---


    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = HLV_PR_RSTR,  //  <--- SOURCE CSV REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    Source,
     [PromoteAllScalars=true]
    ),

    // === Initial Type Casting ===
    #"Initial Type Casting" = Table.TransformColumnTypes(
    #"Promote Headers",
    {
     {"Worker ID", type number},
     {"Person Status", type text},
     {"Lifecycle Status", type text},     
     {"Contract Group Name", type text},
     {"Worker Start Date", type date},
     {"Worker Last Day of Work (UTC)", type date},
     {"Legal Full Name", type text},
     {"Contract Country Code", type text},
     {"Legal Entity Name", type text},
     {"Worker Type", type text},
     {"Job Title", type text},
     {"Department Level 1", type text},
     {"Department Level 2", type text},
     {"Department Level 3", type text},
     {"Compensation Rate", type number},
     {"Contractor Pay Rate", type text},
     {"Compensation Scale", type text},
     {"Contractor Paid Per", type text},
     {"Compensation Currency", type text},
     {"Employer Cost USD", type number},
     {"Gross Pay USD", type number},
     {"Payroll Event Type", type text},
     {"Is Current Paid Payslip", type text},
     {"Work Hours per Period", type number}
    }
    ),

    // ==========================================================
    // WORKER TYPE NORMALIZATION
    // ==========================================================
    // Deel leaves [Worker Type] blank for the "Person Without a Contract" cohort.
    // Refill it so the FTE Applied Multiplier + IC [Type] resolve. Only touches
    // blank/null cells; every real value is left untouched.
    #"Normalize Worker Type" = Table.TransformColumns(
    #"Initial Type Casting",
    {
     {"Worker Type", each if _ = null or _ = "" then "Person Without a Contract" else _, type text}
    }
    ),

    // ==========================================================
    // FILTER ROSTER BY CURRENT FISCAL YEAR
    // ==========================================================

    // === Filter Dated Terminations ===
    // KEEPS CFY ACTIVES → DISCARDS INACTIVES FROM PFYs.
    #"Filter Dated Terminations" = Table.SelectRows(
    #"Normalize Worker Type",
     each
     [#"Worker Last Day of Work (UTC)"] = null
     or
     [#"Worker Last Day of Work (UTC)"] >= Filter_Date
    ),

    // === Split Contractor Pay Rate Into Amount + Currency ===

    // PAY RATES
    #"Added Contractor Rate" = Table.AddColumn(
    #"Filter Dated Terminations",
     "Contractor Rate",
     each Number.From(Text.Select([Contractor Pay Rate], {"0".."9", "."})),
     type number
    ),

    // CURRENCY
    #"Added Contractor Currency" = Table.AddColumn(
    #"Added Contractor Rate",
     "Contractor Currency",
     each Text.Select([Contractor Pay Rate], {"A".."Z"}),
     type text
    ),

    // DROP CONTRACTOR PAY RATE PREDECESSOR
    #"Drop Contractor Pay Rate Predecessor" = Table.RemoveColumns(
    #"Added Contractor Currency",
     {"Contractor Pay Rate"}     //  <--- DROPPED PREDECESSOR ---
    ),

    // CURRENT PAYSLIP BOOLEAN
    #"Boolean CPP" = Table.AddColumn(
    #"Drop Contractor Pay Rate Predecessor",
    "ICPP",
     each
     if [Is Current Paid Payslip] = "true" and [Gross Pay USD] <> null then 1
     else 0,
     type number
    ),

    // DROP BOOLEAN PREDECESSOR
    #"Drop Boolean Predecessor" = Table.RemoveColumns(
    #"Boolean CPP",
     {"Is Current Paid Payslip"}  //  <--- DROPPED PREDECESSOR ---
    ),

    // ==========================================================
    // COLUMN UNIFICATIONS
    // ==========================================================

    // === Pay Scales ===
    #"Add Pay Scale" = Table.AddColumn(
    #"Drop Boolean Predecessor",
    "Pay Scale",
     each
     if ([Compensation Scale] ?? "") = "" and ([Contractor Paid Per] ?? "") = "" then null
     else
     if ([Compensation Scale] ?? "") <> "" then Text.Proper([Compensation Scale])
     else [Contractor Paid Per],
     type text
    ),

    // DROP SCALE PREDECESSORS
    #"Drop Scale Predecessors" = Table.RemoveColumns(
    #"Add Pay Scale",
    {
     "Compensation Scale",  //  <--- DROPPED PREDECESSOR ---
     "Contractor Paid Per"  //  <--- DROPPED PREDECESSOR ---
    }
    ),

    // === Currency ISOs ===
    #"Add ISOs" = Table.AddColumn(
    #"Drop Scale Predecessors",
    "ISO",
     each
     if ([Compensation Currency] ?? "") = "" and ([Contractor Currency] ?? "") = "" then null
     else
     if ([Compensation Currency] ?? "") <> "" then [Compensation Currency]
     else [Contractor Currency],
     type text
    ),

    // DROP ISO PREDECESSORS
    #"Drop ISO Predecessors" = Table.RemoveColumns(
    #"Add ISOs",
    {
     "Compensation Currency",  //  <--- DROPPED PREDECESSOR ---
     "Contractor Currency"     //  <--- DROPPED PREDECESSOR ---
    }
    ),

    // === Pay Rates ===
    #"Add Pay Rates" = Table.AddColumn(
    #"Drop ISO Predecessors",
    "Pay Rate",
     each
     if [Compensation Rate] = null and [Contractor Rate] = null then null
     else
     if [Compensation Rate] <> null then [Compensation Rate]
     else [Contractor Rate],
     type number
    ),

    // DROP RATE PREDECESSORS
    #"Drop Pay Rate Predecessors" = Table.RemoveColumns(
    #"Add Pay Rates",
    {
     "Compensation Rate",  //  <--- DROPPED PREDECESSOR ---
     "Contractor Rate"     //  <--- DROPPED PREDECESSOR ---
    }
    )

in
    #"Drop Pay Rate Predecessors"

//  [END OF BLOCK]