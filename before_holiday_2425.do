clear all
set memory 20g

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

local holi_dates_2024 "2024-07-04 2024-09-02 2024-11-28 2024-12-24"
local holi_dates_2025 "2025-07-04 2025-09-01 2025-11-27 2025-12-24"
local labels IndependenceDay LaborDay Thanksgiving Christmas
local n : word count `holi_dates_2024'
local m : word count `holi_dates_2025'
assert `n' == `m'


forvalues i = 1/`n' {
    local label : word `i' of `labels'
    dis "===========================`label'==========================="
    dis "Date Processing for `label':"
    gen tokenized_`i' = 0
    gen tokenized_post_`i' = 0
    gen rele_day = 0
    forvalues k = 1/`total_len' {
        gen rele_d`k' = 0
        gen tokenized_`i'_rele_d`k' = 0
        gen tokenized_post_`i'_rele_d`k' = 0
    }

    foreach year in 2025 2024{
        local holi_date : word `i' of `holi_dates_`year''
        quietly sum day if date < date("`holi_date'","YMD")
        local lastday_`year' = r(max)

        quietly replace tokenized_`i' = 1 if treated_day<=`lastday_2025'
        quietly replace tokenized_post_`i' = 1 if (treated_day<=`lastday_2025') & (day>=treated_day)
        quietly replace rele_day = day-`lastday_`year'' if (day-`lastday_`year''>=-`w1') & (day-`lastday_`year''<=`w2')
        
        forvalues k = 1/`total_len' {
            local rel_t = `k' - `w1' - 1
            gen token_`label'_`year'_d`k' = ( day-`lastday_`year''== `rel_t') & (tokenized_`i'==1)
            gen non_`label'_`year'_d`k' = ( day-`lastday_`year''== `rel_t') & (tokenized_`i'==0)
            quietly replace rele_d`k' = 1 if  day-`lastday_`year''== `rel_t'
            quietly replace tokenized_`i'_rele_d`k' = tokenized_`i'*rele_d`k'
            quietly replace tokenized_post_`i'_rele_d`k' = tokenized_post_`i'*rele_d`k'
            local h=(`k'-`w1' -1)
            label var token_`label'_`year'_d`k' "`h'"
            label var non_`label'_`year'_d`k' "`h'"
            label var tokenized_post_`i'_rele_d`k' "`h'"
        }
        quietly replace token_`label'_`year'_d`w1' = 0
        quietly replace non_`label'_`year'_d`w1' = 0
        quietly replace tokenized_post_`i'_rele_d`w1' = 0

        replace rele_day = rele_day + `w1' //avoid negative value
    }

    dis "Regression for `label':"
    foreach regressor of varlist `target_varlist'{
        dis "----------------------------------"
        dis "regressing on `regressor' (around `label')"

        reghdfe `regressor' tokenized_post_`i'_rele_d* if rele_day!=., ///
            absorb(tic_num rele_day) vce(cluster day tic_num)
        coefplot, keep(tokenized_post_`i'_rele_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) title("`label'")
        graph export "`output_file_path'/`label'-`regressor'-`treated_date_var'-`w1'_`w2'.pdf", replace 

        coefplot_2lines if (day>=`lastday_2024'-`w1') & (day<=`lastday_2024'+`w2'), ///
            y_var(`regressor') w1(`w1') w2(`w2') ///
            title("`regressor' 2024") plotname("`regressor'_2024") ///
		    tokenized_d(token_`label'_2024_d*) nontokenized_d(non_`label'_2024_d*) ///
            fe("tic_num") cluster("tic_num") nolegend
        
        coefplot_2lines if (day>=`lastday_2025'-`w1') & (day<=`lastday_2025'+`w2'), ///
            y_var(`regressor') w1(`w1') w2(`w2') ///
            title("`regressor' 2025") plotname("`regressor'_2025") ///
            tokenized_d(token_`label'_2025_d*) nontokenized_d(non_`label'_2025_d*) ///
		    fe("tic_num") cluster("tic_num") nolegend


        graph combine `regressor'_2024 `regressor'_2025, title("`label'") name("graph`i'", replace)
        graph export "`output_file_path'/`label'-`regressor'-`treated_date_var'-`w1'_`w2'-2.pdf", replace
        graph drop `regressor'_2024 `regressor'_2025 "graph`i'"
    }

    drop token_* non_* tokenized_`i' tokenized_post_`i' rele_day rele_d* tokenized_`i'_rele_d* tokenized_post_`i'_rele_d* //save space
}

    
