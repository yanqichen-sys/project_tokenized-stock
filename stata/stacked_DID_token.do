clear all
set memory 20g


//=========================================================
// Calling Code Example
//=========================================================
* Arguments description (in order):
* arg 1: project_root       - Path to the project root directory (e.g., ".")
* arg 2: logfile            - Path for the log file
* arg 3: input_file         - Path to the input raw/cleaned CSV data
* arg 4: output_dta         - Path to save the stacked DID DTA data
* arg 5: output_pdf_folder  - Directory path to save regression plots (PDFs)
* arg 6: liquidity_varlist  - List of dependent variables for regression (space-separated)
* arg 7: w1                 - Length of pre-event window
* arg 8: w2                 - Length of post-event window
* arg 9: winsor_cutoff      - Percentile for winsorization (e.g., 99; pass "False" to disable)
* arg 10: treatment_date_var- Variable name for the treatment group event date
* arg 11: control_date_var  - Variable name for the control group event date (to compute transfer_gap)
* arg 12: gap_filter_cond   - Custom condition to filter transfer_gap. 
*                             Examples: 
*                               "[30, +inf)"              -> "transfer_gap >= 30"
*                               "(-inf, -30] U [30, +inf)"-> "abs(transfer_gap) >= 30"  (or "transfer_gap >= 30 | transfer_gap <= -30")
*                               "(-inf, -30]"             -> "transfer_gap <= -30"
*                             Pass "" if no additional gap filter is needed.
* arg 13: panel_id          - Variable name for panel data ID (individual level)
* arg 14: time_id           - Variable name for panel data time (time level)

// Args: project_root logfile input_file output_dta output_pdf_folder liquidity_varlist w1 w2 winsor_cutoff treatment_date_var control_date_var gap_filter_cond panel_id time_id
args project_root logfile input_file output_dta output_pdf_folder liquidity_varlist w1 w2 winsor_cutoff treatment_date_var control_date_var gap_filter_cond panel_id time_id

if "`project_root'" != "" {
    cd "`project_root'"
    adopath + "`project_root'/stata/ado" // Register ADO folder
}
capture log close
log using "`logfile'", replace

/*----------------------------------Data Loading & Cleaning----------------------------------*/

import delimited "`input_file'", case(preserve) clear 

local xline = `w1'+0.5

* winsor liquidity measures (only if cutoff is specified)
if "`winsor_cutoff'" != "False" {
    local orig_vars "`liquidity_varlist'"
    winsor2 `orig_vars', cuts(0 `winsor_cutoff') suffix(_w)
    local new_vars ""
    foreach v of local orig_vars {
        local new_vars "`new_vars' `v'_w"
    }
    local liquidity_varlist "`orig_vars' `new_vars'"
}

dis "liquidity_varlist: `liquidity_varlist'"

capture mkdir "`output_pdf_folder'"
* convert str-type date variables to date-type
unab vlist : *first* `time_id'
local vlist : list uniq vlist
foreach v of local vlist {
    gen double `v'_num = date(substr(`v', 1, 10), "YMD")
    order `v'_num, before(`v')
    drop `v'
    rename `v'_num `v'
    format `v' %td
}

replace transfer_gap = `treatment_date_var' - `control_date_var'

* convert str-type date variables ending with _80, _85, _90, _95 to numeric
ds *_80 *_85 *_90 *_95, has(type string)

* Batch convert to numeric
foreach v in `r(varlist)' {
    destring `v', replace ignore("%")
    * Uncomment the next line to store as proportions (e.g., 0.8204)
    * replace `v' = `v' / 100
}

* encode panel_id
egen `panel_id'_num = group(`panel_id')

* filter: apply custom external filter condition
if "`gap_filter_cond'" != "" {
    keep if `gap_filter_cond'
}


/*----------------------------------Stacking Prep & Regression----------------------------------*/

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
==============================================
Variables generated that can be specified:
tokenized_d* nontokenized_d* 

Other variables generated:
rele_time cohort treated_post
sum_treat sum_ctrl sum_all
`panal_id'_num (If `panal_id' is not numeric)

Labels generated:
tokenized_d`k': `k'-`w1'-1 (which is, the corresponding rele_day)
same with nontokenized_d`k'
*/

stacking_prep, ///
    panel_id(`panel_id') ///
    time_id(`time_id') ///
    treat_time(`treatment_date_var') ///
    w1(`w1') w2(`w2') ///
    treat_prefix(tokenized_d) ///
    ctrl_prefix(nontokenized_d) ///
    saving("`output_dta'") replace


use "`output_dta'", clear
display _N


* stacked did
foreach regressand in `liquidity_varlist'{
    dis _n _n
    dis "Current regressand: `regressand'"
    
    reghdfe `regressand' treated_post, absorb(`panel_id'_num#cohort `time_id'#cohort) vce(cluster `panel_id'_num `time_id') nocons
    
    * Plotting
    reghdfe `regressand' tokenized_d*, absorb(`panel_id'_num#cohort `time_id'#cohort) vce(cluster `panel_id'_num `time_id') nocons
    
    coefplot, keep(tokenized_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("`regressand'") xlabel(, labsize(tiny))
    
    graph export "`output_pdf_folder'/`regressand'.pdf", replace
}

log close