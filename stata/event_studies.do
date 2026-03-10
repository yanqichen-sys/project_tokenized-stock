clear

// Args: root_path logfile input_dta output_dta target_varlist  treatment_date_var window_start window_end
args project_root logfile input_file output_file_path target_varlist treated_date_var w1 w2

if "`project_root'" != "" {
    cd "`project_root'"
	adopath + "`project_root'/stata/ado" // Register ADO folder
}
capture log close
log using "`logfile'",replace


/*----------------------------------Data Loading & Cleaning----------------------------------*/

capture mkdir "`output_file_path'"

use "`input_file'", clear
egen tic_num = group(tic)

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
bysort tic: egen max_day = max(day)
bysort tic: egen min_day = min(day)
gen daysrange_tic = max_day - min_day + 1 
bysort tic: egen dayscount_tic = count(day)
gen days_gap = daysrange_tic - dayscount_tic
drop if days_gap > 0

// Create treatment day index per ticker
bysort tic: egen treated_day = mean(cond(`treated_date_var' == date, day, .))

summarize day, meanonly
gen day24 = day + r(day)


/*----------------------------------Date Processing & Analysis----------------------------------*/
local total_len = `w1' + 1 + `w2'
local xline = `w1' +0.5

local holi_dates_2024 "2024-07-04 2024-09-02 2024-11-28"
local holi_dates_2025 "2025-07-04 2025-09-01 2025-11-27"
local labels IndependenceDay LaborDay Thanksgiving
local n : word count `holi_dates_2024'
local m : word count `holi_dates_2025'
assert `n' == `m'

forvalues i = 1/`n' {
    local label : word `i' of `labels'
    dis "===========================`label'==========================="
    dis "Date Processing for `label':"
    gen tokenized_`i' = 0

    foreach year in 2025 2024{
        local holi_date : word `i' of `holi_dates_`year''
        quietly sum day if date < date("`holi_date'","YMD")
        local lastday_`year' = r(max)

        replace tokenized_`i' = 1 if treated_day<=`lastday_2025'
        
        forvalues k = 1/`total_len' {
            local rel_t = `k' - `w1' - 1
            gen token_`label'_`year'_d`k' = ( day-`lastday_`year''== `rel_t') & (tokenized_`i'==1)
            gen non_`label'_`year'_d`k' = ( day-`lastday_`year''== `rel_t') & (tokenized_`i'==0)
            local h=(`k'-`w1' -1)
            label var token_`label'_`year'_d`k' "`h'"
            label var non_`label'_`year'_d`k' "`h'"
        }
        replace token_`label'_`year'_d`w1' = 0
        replace non_`label'_`year'_d`w1' = 0
    }

    dis "Regression for `label':"
    foreach regressor of varlist `target_varlist'{
        dis "----------------------------------"
        dis "regressing on `regressor' (around `label')"

        reghdfe `regressor' token_`label'_2024_d* ///
            if (tokenized_`i'==1) & (day>=`lastday_2024'-`w1') & (day<=`lastday_2024'+`w2'), ///
            absorb(tic_num) vce(cluster tic_num) nocons
        coefplot, keep(token_`label'_2024_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("token 2024") ///
            name("token_2024", replace)

        reghdfe `regressor' token_`label'_2025_d* ///
            if (tokenized_`i'==1) & (day>=`lastday_2025'-`w1') & (day<=`lastday_2025'+`w2'), ///
            absorb(tic_num) vce(cluster tic_num) nocons
        coefplot, keep(token_`label'_2025_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("token 2025") ///
            name("token_2025", replace)

        reghdfe `regressor' non_`label'_2024_d* ///
            if (tokenized_`i'==0) & (day>=`lastday_2024'-`w1') & (day<=`lastday_2024'+`w2'), ///
            absorb(tic_num) vce(cluster tic_num) nocons
        coefplot, keep(non_`label'_2024_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("non-token 2024") ///
            name("non_2024", replace)

        reghdfe `regressor' non_`label'_2025_d* ///
            if (tokenized_`i'==0) & (day>=`lastday_2025'-`w1') & (day<=`lastday_2025'+`w2'), ///
            absorb(tic_num) vce(cluster tic_num) nocons
        coefplot, keep(non_`label'_2025_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("non-token 2025") ///
            name("non_2025", replace)

        graph combine token_2024 token_2025 non_2024 non_2025, cols(2) title("`label'") name("graph`i'", replace)
        graph export "`output_file_path'/`label'-`i'-`treated_date_var'-`w1'_`w2'.pdf", replace
        graph drop token_2024 token_2025 non_2024 non_2025 "graph`i'"
    }
        
}

    
