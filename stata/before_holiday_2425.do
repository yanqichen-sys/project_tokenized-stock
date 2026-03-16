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

summarize day, meanonly
gen day24 = day + r(day)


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

    // 3. generate all dummy variables based on clean rele_day
    forvalues k = 1/`total_len' {
        local rel_t = `k' - `w1' - 1
        
        gen rele_d`k' = (rele_day == `rel_t')
        
        // treat_rele_d* measure the difference between treatment group and control group in 2024
        gen treat_rele_d`k' = tokenized_`i' * rele_d`k'
        // did_rele_d* measure the real effect of token: (2025 treatment group-2025 control gourp)-(2024 treatment group-2024 control gourp)
        gen did_rele_d`k' = tokenized_`i' * is_post_year * rele_d`k'
        
        // variables for plotting parallel trends
        gen token_`label'_2024_d`k' = (rele_day == `rel_t') & (year == 2024) & (tokenized_`i' == 1)
        gen non_`label'_2024_d`k'   = (rele_day == `rel_t') & (year == 2024) & (tokenized_`i' == 0)
        gen token_`label'_2025_d`k' = (rele_day == `rel_t') & (year == 2025) & (tokenized_`i' == 1)
        gen non_`label'_2025_d`k'   = (rele_day == `rel_t') & (year == 2025) & (tokenized_`i' == 0)
        
        // labels
        label var did_rele_d`k' "`rel_t'"
        label var token_`label'_2024_d`k' "`rel_t'"
        label var non_`label'_2024_d`k' "`rel_t'"
        label var token_`label'_2025_d`k' "`rel_t'"
        label var non_`label'_2025_d`k' "`rel_t'"
        label var treat_rele_d`k' "`rel_t'"
    }
    tab date if rele_day==0
    
    // 4. drop value for the baseline day  (relative day -1) (the day before lastday)
    quietly replace treat_rele_d`w1' = 0
    quietly replace did_rele_d`w1' = 0
    quietly replace token_`label'_2024_d`w1' = 0
    quietly replace non_`label'_2024_d`w1' = 0
    quietly replace token_`label'_2025_d`w1' = 0
    quietly replace non_`label'_2025_d`w1' = 0

    // 5. regression
    dis "Regression for `label':"
    foreach regressor of varlist `target_varlist'{
        dis "----------------------------------"
        dis "regressing on `regressor' (around `label')"
    
        //-------------------------------------plot 1-------------------------------------               
        //coef of blue line = 2025 token; coef of red line = 2025 nontoken
        coefplot_2lines if (year == 2024) & (rele_day != .), ///
            y_var(`regressor') w1(`w1') w2(`w2') ///
            title("`regressor' 2024") plotname("plot2024") ///
            tokenized_d(token_`label'_2024_d*) nontokenized_d(non_`label'_2024_d*) ///
            fe("tic_num") cluster("tic_num") nolegend
        
        //coef of blue line = 2024 token; coef of red line = 2024 nontoken
        coefplot_2lines if (year == 2025) & (rele_day != .), ///
            y_var(`regressor') w1(`w1') w2(`w2') ///
            title("`regressor' 2025") plotname("plot2025") ///
            tokenized_d(token_`label'_2025_d*) nontokenized_d(non_`label'_2025_d*) ///
            fe("tic_num") cluster("tic_num") nolegend
        
        graph combine plot2024 plot2025, title("`label' - `regressor'") name("graph`i'", replace)
        graph export "`output_file_path'/`label'-`regressor'-`treated_date_var'-`w1'_`w2'-2lines.pdf", replace
        graph drop plot2024 plot2025 "graph`i'"
        
        //-------------------------------------plot 2------------------------------------- 
        // DiD parallel trend: coef = (2025 token -2025 nontoken)
        reghdfe `regressor' treat_rele_d* if (year == 2024) & (rele_day != .), ///
            absorb(tic_num i.rele_day) vce(cluster tic_num)
        coefplot, keep(treat_rele_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) title("`regressor' - 2024") ytitle("`regressor'") name("diff_2024")
        
        //DiD parallel trend: = (2024 token -2024 nontoken)
        reghdfe `regressor' treat_rele_d* if (year == 2025) & (rele_day != .), ///
            absorb(tic_num i.rele_day) vce(cluster tic_num)
        coefplot, keep(treat_rele_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) title("`regressor' - 2025") ytitle("`regressor'") name("diff_2025")

        graph combine diff_2024 diff_2025, title("`label' - `regressor'") name("graph`i'_diff", replace)
        graph export "`output_file_path'/`label'-`regressor'-`treated_date_var'-`w1'_`w2'-diff.pdf", replace 
        graph drop diff_2024 diff_2025 "graph`i'_diff"


        //-------------------------------------plot 3------------------------------------- 
        // DDD parallel trend: coef = (2025 token -2025 nontoken)-(2024 token -2024 nontoken)
        reghdfe `regressor' did_rele_d* treat_rele_d* if rele_day != ., ///
            absorb(tic_num#year i.year#i.rele_day) vce(cluster tic_num)
            
        coefplot, keep(did_rele_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) title("`label' - `regressor'") ytitle("`regressor'")
        graph export "`output_file_path'/`label'-`regressor'-`treated_date_var'-`w1'_`w2'.pdf", replace 
    }

    drop tokenized_`i' - non_`label'_2025_d`total_len'  // clean up memory
}
log close
