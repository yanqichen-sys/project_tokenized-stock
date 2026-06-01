clear all
set memory 20g

// Args: root_path logfile input_dta output_dta target_varlist  treatment_date_var window_start window_end
args project_root logfile input_file output_file_path target_varlist treated_date_var w1 w2 holi_dates_2024 holi_dates_2025 labels

if "`project_root'" != "" {
    cd "`project_root'"
	adopath + "`project_root'/stata/ado" // Register ADO folder
}
capture log close
log using "`logfile'",replace


/*----------------------------------Data Loading & Cleaning----------------------------------*/

capture mkdir "`output_file_path'"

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
gen year = year(date)
replace year = 2024 if date < date("2025-05-30", "YMD")
sum day
gen day_sdid = day - r(min) + 1

gen log_total_dollar_m = log(total_dollar_m)
gen log_total_n_trades_m = log(total_n_trades_m)
gen log_total_vol_m = log(total_vol_m)

unab expanded : `target_varlist'
dis "`expanded'"

// drop stocks with missing days
bysort tic: egen max_day = max(day)
bysort tic: egen min_day = min(day)
gen daysrange_tic = max_day - min_day + 1 
bysort tic: egen dayscount_tic = count(day)
gen days_gap = daysrange_tic - dayscount_tic
drop if days_gap > 0

egen tic_num = group(tic)

// Create treatment day index per ticker
bysort tic: egen treated_day = mean(cond(`treated_date_var' == date, day, .))



/*----------------------------------Date Processing & Analysis----------------------------------*/
local total_len = `w1' + 1 + `w2'
local xline = `w1'+ 0.5


local n : word count `holi_dates_2024'
local m : word count `holi_dates_2025'
assert `n' == `m'
forvalues i = 1/`n' {
    local label : word `i' of `labels'
    dis "===========================`label'==========================="
    dis "Date Processing for `label':"
    
    // 1. initialize the variables
    gen tokenized_`i' = 0
    gen is_post_year = (year == 2025)
    gen rele_day = . 
    
    // 2. identify event window and treatment group
    local holi_date_25 : word `i' of `holi_dates_2025'
    quietly sum day if date < date("`holi_date_25'","YMD")
    local lastday_2025_fixed = r(max)
    quietly replace tokenized_`i' = 1 if treated_day <= `lastday_2025_fixed'-`w1'


    foreach year in 2025 2024 {
        local holi_date : word `i' of `holi_dates_`year''
        quietly sum day if date < date("`holi_date'","YMD")
        local lastday_`year' = r(max)
        
        // only days within the window are assigned relative day
        quietly replace rele_day = day - `lastday_`year'' if inrange(day - `lastday_`year'', -`w1', `w2')
    }
    replace rele_day = . if inrange(treated_day - `lastday_2025_fixed', -`w1', `w2')


	gen token_post_`label'_2024 = (year == 2024) & (tokenized_`i' == 1) & (rele_day>=0)
    gen non_post_`label'_2024   = (year == 2024) & (tokenized_`i' == 0) & (rele_day>=0)
    gen token_post_`label'_2025 = (year == 2025) & (tokenized_`i' == 1) & (rele_day>=0)
    gen non_post_`label'_2025   = (year == 2025) & (tokenized_`i' == 0) & (rele_day>=0)

	
    // 5. regression
    dis "Regression for `label':"
    foreach regressor of varlist `target_varlist'{
        preserve 

        keep if rele_day!=.
	    drop if `regressor' == .
        xtset tic_num day
        xtdescribe
	    bysort tic: egen dayscount_tic_temp = count(day)
	    drop if dayscount_tic_temp < 2*(`w1'+`w2'+1)

        dis "----------------------------------"
        dis "regressing on `regressor' (around `label')"

		
        // DiD parallel trend: coef = (2025 token -2025 nontoken)
		sdid_mod_ci `regressand' tic_num rele_day token_post_`label'_2024 if rele_day!=. & year==2024, ///
            vce(placebo) max_iter(1e6) zeta_lambda(1e-6) reps(3) seed(2026) graph g2_opt(title("`regressand'-2024")) ///
            control_legend("non-tokenized") treated_legend("tokenized") alpha(30) xline(0.5) ci_reps(100) ci_level(95)
        graph export "`output_file_path'/2024-`label'-`regressand'-`treated_date_var'-`w1'_`w2'-sdid.pdf", replace
    

        sdid_mod_ci `regressand' tic_num rele_day token_post_`label'_2025 if rele_day!=. & year==2025, ///
            vce(placebo) max_iter(1e6) zeta_lambda(1e-6) reps(3) seed(2026) graph g2_opt(title("`regressand'-2025")) ///
            control_legend("non-tokenized") treated_legend("tokenized") alpha(30) xline(0.5) ci_reps(100) ci_level(95)
        graph export "`output_file_path'/2025-`label'-`regressand'-`treated_date_var'-`w1'_`w2'-sdid.pdf", replaceessor'")) ///
        
		graph drop *
        
        restore
        
    }
    drop tokenized_`i' - non_post_`label'_2025
}
log close
