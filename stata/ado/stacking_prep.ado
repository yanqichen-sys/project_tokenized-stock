*! version 1.0.0  30Aug2026
*! Program: stacking_prep
*! Purpose: Prepare Panel Data for Stacked Difference-in-Differences (Stacked DiD)

/*

Exemple:
stacking_prep all_my_covariates, ///
    panel_id(tic) ///
    time_id(day) ///
    treat_time(treated_day) ///
    w1(5) w2(5) ///
    treat_prefix(tokenized_d) ///
    ctrl_prefix(nontokenized_d) ///
    saving("stacked_data.dta") replace

(time_id is required to be consecutive integers)

Alternatively, if directly replace the data in memory (without saving to disk):
stacking_prep, panel_id(tic) time_id(day) treat_time(treated_day) w1(5) w2(5) clear

==============================================
Variables generated that can be specified:
tokenized_d* nontokenized_d* 

Other variables generated:
rele_time cohort treated_post
sum_treat sum_ctrl sum_all
`panal_id'_num (If `panal_id' is not numeric)

Labels generated:
tokenized_d`k': `k'-`w1'-1 (which is, rele_day)
same with nontokenized_d`k'

*/
program define stacking_prep
    version 14.0
    
    // Syntax parsing: define required inputs and optional configurations
    syntax [varlist(default=none)], ///
        panel_id(varname) ///        // Individual ID variable (e.g., tic)
        time_id(varname numeric) /// // Time ID variable (e.g., day or rele_week, must be consecutive integers)
        treat_time(varname numeric) /// // Treatment time for the individual (e.g., treated_day)
        w1(integer) ///              // Pre-treatment window length
        w2(integer) ///              // Post-treatment window length
        [ ///
        treat_prefix(string) ///     // Prefix for treatment group dummies, default treat_d
        ctrl_prefix(string)  ///     // Prefix for control group dummies, default ctrl_d
        saving(string) ///           // File path for saving output
        replace ///                  // Whether to overwrite existing file
        clear ///                    // Allow replacing data in memory
        ]

    // ---------------------------------------------------------
    // Parameter validation and default values
    // ---------------------------------------------------------
    if `w1' <= 0 | `w2' < 0 {
        di as error "Error: w1 (pre-window) must be > 0 and w2 (post-window) must be >= 0."
        exit 198
    }

    if "`treat_prefix'" == "" local treat_prefix "treat_d"
    if "`ctrl_prefix'" == ""  local ctrl_prefix "ctrl_d"
    
    if "`clear'" == "" & "`saving'" == "" {
        di as error "Error: You must specify either 'clear' (to replace data in memory) or 'saving(filepath)'."
        exit 198
    }

    // ---------------------------------------------------------
    // Step 1: Data preparation and cleaning
    // ---------------------------------------------------------
    di as text "Step 1: Preparing base data..."
    
    // If user specified a varlist, keep only relevant variables to save memory
    if "`varlist'" != "" {
        keep `varlist' `panel_id' `time_id' `treat_time'
    }
    
    capture confirm numeric variable `panel_id'
    if _rc != 0 { // If return code is non-zero, it indicates the variable is of string type
        di as text "Step 4.5: Panel ID '`panel_id'' is string. Creating a numeric version..."
        
        local num_panel_id "`panel_id'_num" // Automatic naming rule: original variable name + "_num"
        
        capture drop `num_panel_id' // Prevent duplicate name error if run multiple times
        egen `num_panel_id' = group(`panel_id')
        label var `num_panel_id' "Numeric version of `panel_id'"
        
        di as text "  - Numeric panel ID created: `num_panel_id'"
    }

    // Ensure no completely duplicate observations
    duplicates drop `panel_id' `time_id', force
    
    tempfile base_data stacked_accum
    save "`base_data'", replace
    
    // Initialize an empty dataset for stacking
    clear
    save "`stacked_accum'", emptyok replace

    // ---------------------------------------------------------
    // Step 2: Core stacking procedure
    // ---------------------------------------------------------
    di as text "Step 2: Stacking cohorts for window [-`w1', +`w2']..."
    
    use "`base_data'", clear
    // Identify all treatment time points (cohorts)
    levelsof `treat_time' if !missing(`treat_time'), local(cohort_times)

    foreach t of local cohort_times {
        quietly {
            use "`base_data'", clear
            
            // 1. Compute relative time
            gen rele_time = `time_id' - `t'
            
            // 2. Restrict to time window [-w1, +w2]
            keep if rele_time >= -`w1' & rele_time <= `w2'
            
            // 3. Sample selection (core logic of Stacked DiD)
            // Group A: currently treated units in this cohort
            // Group B: clean controls (never treated, or treated after the end of this window)
            keep if (`treat_time' == `t') | ///
                    (`treat_time' > `t' + `w2') | ///
                    missing(`treat_time')
            
            // 4. Generate stacking characteristic variables
            gen cohort = `t'
            gen treated_post = (`treat_time' == `t') & (rele_time >= 0)
            
            append using "`stacked_accum'"
            save "`stacked_accum'", replace
        }
        di as text "  - Appended cohort: `t'"
    }

    // ---------------------------------------------------------
    // Step 3: Create event study dummy variables
    // ---------------------------------------------------------
    di as text "Step 3: Creating event study dummies..."
    use "`stacked_accum'", clear

    local total_len = `w1' + 1 + `w2'

    forvalues k = 1/`total_len' {
        local rel_t = `k' - `w1' - 1
        
        // Relative time dummy for treatment group
        gen `treat_prefix'`k' = (rele_time == `rel_t') & (`treat_time' == cohort)
        
        // Relative time dummy for control group
        gen `ctrl_prefix'`k' = (rele_time == `rel_t') & (`treat_time' != cohort)
        
        // Add labels for easier interpretation of regression results
        label var `treat_prefix'`k' "`rel_t'"
        label var `ctrl_prefix'`k' "`rel_t'"
    }

    // ---------------------------------------------------------
    // Step 4: Logical validation and handling of multicollinearity
    // ---------------------------------------------------------
    di as text "Step 4: Verifying logical integrity and normalizing baseline..."
    quietly {
        egen sum_treat = rowtotal(`treat_prefix'*)
        egen sum_ctrl  = rowtotal(`ctrl_prefix'*)
        gen sum_all    = sum_treat + sum_ctrl
        
        // Logical check: in the stacked dataset, each row must belong to exactly one relative time and one group
        assert sum_treat <= 1
        assert sum_ctrl  <= 1
        assert sum_all   == 1
        
        drop sum_treat sum_ctrl sum_all
        
        // Remove perfect multicollinearity: set t = -1 (i.e., k = w1) as baseline period to zero
        replace `treat_prefix'`w1' = 0
        replace `ctrl_prefix'`w1' = 0
    }

    // ---------------------------------------------------------
    // Step 5: Output results
    // ---------------------------------------------------------
    if "`saving'" != "" {
        save "`saving'", `replace'
        di as text "Success: Stacked data saved to `saving'"
    }
    else {
        di as text "Success: Stacked data is now loaded in memory."
    }

end