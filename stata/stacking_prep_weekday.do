
/*----------------------------------Part 1: Setup & Arguments----------------------------------*/


clear

// Args: root_path logfile input_dta output_dta target_varlist  treatment_date_var window_start window_end
args project_root logfile input_file output_file target_varlist treated_date_var w1 w2 target_weekday

if "`project_root'" != "" {
    cd "`project_root'"
	adopath + "`project_root'/stata/ado" // Register ADO folder
}
capture log close
log using "`logfile'",replace


/*----------------------------------Part 2: Data Loading & Cleaning----------------------------------*/

use "`input_file'", clear

if "`target_varlist'" == "all" {
    ds, has(type numeric)
    local target_varlist `r(varlist)'
}


// convert str variable to 
local date_varlist date deploy_date_rbh deploy_date_ondo block_date_rbh mint_date_xst
foreach v of local date_varlist {
    rename `v' str_`v'
    gen `v' = date(str_`v',"YMD")
    format `v' %td
    drop str_`v'
}
gen first_date = min(deploy_date_rbh, deploy_date_ondo, mint_date_xst)

// drop stocks with missing days
drop if date < date("2025-05-01","YMD")
bysort tic: egen max_day = max(day)
bysort tic: egen min_day = min(day)
gen daysrange_tic = max_day - min_day + 1 
bysort tic: egen dayscount_tic = count(day)
gen days_gap = daysrange_tic - dayscount_tic
drop if days_gap > 0

// Create treatment day index per ticker
bysort tic: egen treated_day = mean(cond(`treated_date_var' == date, day, .))


keep `target_varlist' `date_varlist' day weekday treated_day tic

gen rele_week = .
levelsof treated_day if !missing(treated_day), local(cohort_days)
tempfile base_data
save "`base_data'"

// Initialize storage for stacked data
clear
tempfile stacked_accum
save "`stacked_accum'", emptyok


/*----------------------------------Part 3: Stacking Process----------------------------------*/

display "Stacking: [-`w1', +`w2']"

use "`base_data'", clear
foreach t of local cohort_days {
    quietly {
        use "`base_data'", clear
        
        keep if weekday == "`target_weekday'"
        quietly sum day if day >= `t'
        local firstday = r(min)
        
        sort day
        by day: gen byte first_in_day = (_n == 1) 
        gen day_seq = sum(first_in_day)
        by day: egen day_rank = max(day_seq)
        summarize day_rank if day == `firstday', meanonly
        local base_rank = r(mean)
        replace rele_week = day_rank - `base_rank'
        drop first_in_day day_seq day_rank

        //  Filter Time Window: [t - w1, t + w2]
        keep if rele_week >= -`w1' & rele_week <= `w2'
        
        /* 3. Filter Units (The Stacked DID Logic) */
        /* Group A: Treated units in THIS cohort (treated_day == t) */
        /* Group B: Clean Controls (Never treated OR treated AFTER this window ends) */
        keep if (treated_day == `t') | ///
                (treated_day > `t' + `w2') | ///
                missing(treated_day)
        
        // Stacking variables
        gen cohort = `t'
        gen treated_post = (treated_day == `t') & (rele_week >= 0)
        
        append using "`stacked_accum'"
        save "`stacked_accum'", replace
    }
    display "Cohort: `t'"
}


/*----------------------------------Part 4: Event Dummies & Check----------------------------------*/


use "`stacked_accum'", clear

// Generate event dummies for each relative period
local total_len = `w1' + 1 + `w2'
display "Creating event dummies..."

forvalues k = 1/`total_len' {
    local rel_t = `k' - `w1' - 1
    gen tokenized_d`k' = (rele_week == `rel_t') & (treated_day == cohort)
    gen nontokenized_d`k' =(rele_week == `rel_t') & (treated_day != cohort)
    local h=(`k'-`w1' -1)
	label var tokenized_d`k' "`h'"
    label var nontokenized_d`k' "`h'"
}


// each observation should have at most one tokenized_d == 1
// each observation should have at most one nontokenized_d == 1
// each observation should have exactly one (tokenized_d == 1 or nontokenized_d ==1)
egen sum_token = rowtotal(tokenized_d*)
egen sum_nontoken = rowtotal(nontokenized_d*)
gen sum_day_dummy = sum_token + sum_nontoken
assert sum_token <= 1
assert sum_nontoken <= 1
assert sum_day_dummy == 1
drop sum_token sum_nontoken sum_day_dummy


// Set period -1 to zero
replace tokenized_d`w1' = 0
replace nontokenized_d`w1' = 0
egen tic_num = group(tic)

display "Saving: `output_file'"
save "`output_file'", replace

log close