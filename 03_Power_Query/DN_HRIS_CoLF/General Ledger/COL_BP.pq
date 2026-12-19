/*  
    GL | COL_BP
    Created by: Andrew Fields, FMVA®
    Purpose: CFY Actuals By Practice
    Use Case:
     Cost of Labor Contribution
     By Practice Grain
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = CIS_BP,  //  <--- SOURCE CSV REFERENCE (practice-grain GL, shared w/ AB_REV) ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === DROP BOTTOM ROW TOTAL ===
    #"DROP BOTTOM ROW TOTAL" = Table.RemoveLastN(
    Source,
     1
    ),

    // === DROP HEADER IMPAIRMENTS ===
    #"DROP HEADER IMPAIRMENTS" = Table.Skip(
    #"DROP BOTTOM ROW TOTAL",
     5
    ),

    // === DROP IMMATERIAL COL ===
    #"DROP IMMATERIAL COL" = Table.RemoveColumns(
    #"DROP HEADER IMPAIRMENTS",
     {"Column5"}
    ),

    // === PROMOTE HEADERS ===
    #"PROMOTE HEADERS" = Table.PromoteHeaders(
    #"DROP IMMATERIAL COL",
     [PromoteAllScalars=true]
    ),

    // === EXPLICIT TYPE CASTING ===
    #"EXPLICIT TYPE CASTING" = Table.TransformColumnTypes(
    #"PROMOTE HEADERS",
    {
     {"Period", type date},
     {"Practice", type text},
     {"Acct.", type text},
     {"Acct. #", type text},
     {"Sum of Amount", type number}
    }
    ),

    // === FILTER OUT CONTRA ACCTS ===
    #"FILTER OUT CONTRA ACCTS" = Table.SelectRows(
    #"EXPLICIT TYPE CASTING",
    each
     ([Practice] <> "- None -")  //  <--- DROPS CONTRAS ---
    ),

    // === FILTER PERIODS ===
    // CURRENT FISCAL YEAR PERIODS ONLY
    #"FILTER PERIODS" = Table.SelectRows(
    #"FILTER OUT CONTRA ACCTS",
    each
    [Period] > #date(2025, 12, 31)
    ),

    // === NORMALIZE ACCT NAMES ==
    #"NORMALIZE ACCT NAMES" = Table.TransformColumns(
    #"FILTER PERIODS",
    {
    {
     "Acct.",
     each
     Text.AfterDelimiter(_, ": "),
     type text
    }
    }
    ),

    // === FIX PRACTICE LABELING (EXPERIENCE) ==
    #"FIX PRACTICE LABELING" = Table.AddColumn(
    #"NORMALIZE ACCT NAMES",
    "Practice_2",
    each
    if [Practice] = "Experience" then "Consulting"
    else [Practice],
    type text
    ),

    // === DROP PRACTICE PREDECESSOR ===
    #"DROP PRACTICE PREDECESSOR" = Table.RemoveColumns(
    #"FIX PRACTICE LABELING",
     {"Practice"}                  // <--- SOURCE PREDECESSOR ---
    ),

    // === RENAME PRACTICE_2 ===
    #"RENAME PRACTICE_2" = Table.RenameColumns(
    #"DROP PRACTICE PREDECESSOR",
     {{"Practice_2", "Practice"}}  //  <--- P2 BECOMES PRACTICE ---
    ),

    // ==========================================================
    // LEFT OUTER JOIN (COL_BP → CARL)
    // ==========================================================

    // === NESTED JOIN 0 ===
    #"NESTED JOIN 0" = Table.NestedJoin(
    #"RENAME PRACTICE_2",
     {"Acct. #"},          //  <--- PRIMARY JOIN KEY ---
     CARL,                 //  <--- GL ACCOUNT MAPPING ---
     {"Acct_No"},          //  <--- SECONDARY JOIN KEY ---
     "CARL",
     JoinKind.LeftOuter
    ),

    // === TABLE EXPANSION 0 ===
    #"TABLE EXPANSION 0" = Table.ExpandTableColumn(
    #"NESTED JOIN 0",
     "CARL",
     {"Census", "H1", "H2", "Burden_Flag"},
     {"Census", "H1", "H2", "Burden_Flag"}
    ),

    // === DROP NULL VALUES ===
    #"DROP NULL VALUES" = Table.SelectRows(
    #"TABLE EXPANSION 0",
     each
     ([Burden_Flag] <> null)  //  <--- DROPS NON-COL ACCOUNTS FROM POPULATION ---
    ),

    // === DROP BURDEN FLAG ===
    #"DROP BURDEN FLAG" = Table.RemoveColumns(
    #"DROP NULL VALUES",
     {"Burden_Flag"}          //  <--- CARL PREDECESSOR ---
    ),

    // === ROW SORTING (PERIOD + IS ACCOUNT FLOW)
    #"ROW SORTING" = Table.Sort(
    #"DROP BURDEN FLAG",
    {
     {"Period", Order.Ascending},  //  <--- OLDEST TO NEWEST ---
     {"Acct. #", Order.Ascending}  //  <--- MATCHES FLOW OF IS ---
    }
    ),

    // ==========================================================
    // COMMON SIZE CONTRIBUTION MARGIN (BY PRACTICE)
    // ==========================================================

    // === BUFFER BASE ===
    #"BUFFER BASE" = Table.Buffer
    (#"ROW SORTING"),

    // === GROUP TOTALS (PERIOD + ACCT. #) ===
    #"GROUP TOTALS" = Table.Group(
    #"BUFFER BASE",
     {"Period", "Acct. #"},          //  <--- COMMON SIZE GRAIN ---
     {
      {"Grp Total", each List.Sum([Sum of Amount]), type number}
     }
    ),

    // === JOIN GROUP TOTAL BACK ===
    #"JOIN GRP TOTAL" = Table.NestedJoin(
    #"BUFFER BASE",
     {"Period", "Acct. #"},
     #"GROUP TOTALS",
     {"Period", "Acct. #"},
     "GT",
     JoinKind.LeftOuter
    ),

    #"EXPAND GRP TOTAL" = Table.ExpandTableColumn(
    #"JOIN GRP TOTAL",
     "GT",
     {"Grp Total"},
     {"Grp Total"}
    ),

    // === CONTRIBUTION MARGIN % ===
    // EACH PRACTICE'S SHARE OF ITS ACCT. # + PERIOD GROUP
    #"CONTRIBUTION MARGIN" = Table.AddColumn(
    #"EXPAND GRP TOTAL",
     "CM %",
     each
     if [Grp Total] = null or [Grp Total] = 0 then null
     else [Sum of Amount] / [Grp Total],
     Percentage.Type
    ),

    // === DROP JOIN HELPER ===
    #"DROP GRP TOTAL" = Table.RemoveColumns(
    #"CONTRIBUTION MARGIN",
     {"Grp Total"}
    ),

    // ==========================================================
    // FINAL COLUMN ORDERING
    // ==========================================================

    #"FINAL COLUMN ORDERING" = Table.ReorderColumns(
    #"DROP GRP TOTAL",
    {
     "Census",
     "H1",
     "H2",
     "Acct. #",
     "Acct.",
     "Practice",
     "Period",
     "Sum of Amount",
     "CM %"
    }
    )

in
    #"FINAL COLUMN ORDERING"

//  [END OF BLOCK]