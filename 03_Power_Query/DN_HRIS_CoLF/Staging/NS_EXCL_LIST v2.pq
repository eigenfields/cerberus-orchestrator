/*
    NetSuite |  NS_EXCL_LIST
    Created by: Andrew Fields, FMVA®
    Purpose: Exclusion List
    Source: HLV_PR_IC_Labor    
    
    Use Case: 
     Deduplicates NetSuite contractors who have allocations
     Creates a by row list 
     Joins to EMP_DTL for exclusionary rules
     Lets one forecast inform the other (Contractors → FTEs)
*/

let

    // ==========================================================
    // SOURCE
    // ==========================================================

     Source = HLV_PR_IC_Labor,  //  <--- DIRECT CSV REFERENCE ---

    // ==========================================================
    // SCHEMA NORMALIZATION
    // ==========================================================

    // === Drop Immaterial Columns ===
    #"Drop Immaterial Columns" = Table.RemoveColumns(
    Source,
    {
     "Column3", 
     "Column4", 
     "Column5", 
     "Column6", 
     "Column7"
    }
    ),

    // === Promote Headers ===
    #"Promote Headers" = Table.PromoteHeaders(
    #"Drop Immaterial Columns", 
     [PromoteAllScalars=true]
    ),

    // === Explicit Type Casting ===
    #"Explicit Type Casting" = Table.TransformColumnTypes(
    #"Promote Headers",
    {
     {"EID", type number},  //  <--- TYPE MUST MATCH EMP_DTL --- 
     {"Asset", type text}
    }
    ),

    // === Deduplicate ===
    #"Deduplicate" = Table.Distinct(
    #"Explicit Type Casting", 
     {"Asset"}
    )

in
    #"Deduplicate"

//  [END OF BLOCK]