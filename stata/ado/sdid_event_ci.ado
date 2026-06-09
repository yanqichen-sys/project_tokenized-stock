*! sdid_event_ci: SDID Event-Study Plot with Permutation-Based Confidence Intervals
*! Version 1.0.0 June 06, 2026
*! Based on Clarke et al (2023) Section 4.4, Equation (8)
*! Reference: https://www.statalist.org/forums/forum/general-stata-discussion/general/1720081
*!
*! Description: Produces an event-study style plot showing the dynamic treatment effect
*!   path from SDID (Ytr_t - Yco_t - baseline) with permutation-based CI bands.
*!   Designed to be called alongside sdid_mod with the same syntax.

/*
Usage:
    sdid_event_ci depvar groupvar timevar treatvar [if] [in], vce(string)
        [ci_reps(integer 50) ci_level(integer 95) ci_color(string)
         seed(integer) reps(integer) covariates(string)
         zeta_lambda(real) zeta_omega(real) min_dec(real) max_iter(real)
         method(string) xline(real) g2_opt(string) graph_export(string, .suffix)]

CI-specific options:
    ci_reps(integer 50)   - Number of permutation replications for CI (default: 50)
    ci_level(integer 95)  - Confidence level (default: 95)
    ci_color(string)      - Color for CI band (default: "gs12%60")

Output:
    An event-study graph: x = time, y = treatment effect path (Equation 8),
    with permutation-based CI band and a horizontal zero line.
*/

program sdid_event_ci, eclass
version 13.0

#delimit ;
    syntax varlist(min=4 max=4) [if] [in], vce(string) 
    [
    seed(numlist integer >0 max=1)
    reps(integer 50)
    covariates(string asis)
    zeta_lambda(real 1e-6)
    zeta_omega(real 1e-6)
    min_dec(real 1e-5)
    max_iter(real 1e4)
    level(integer 95)
    graph
    g1on
    g1_opt(string asis)
    g2_opt(string asis)
    unstandardized
    graph_export(string asis)
    msize(passthru)
    mattitles
    method(string asis)
    returnweights
    generate(string asis)
    verbose
    xline(real -0.5)
    YLINE_opts(string asis)
    control_legend(string)
    treated_legend(string)
    alpha(real 30)
    ci_reps(integer 50)
    ci_level(integer 95)
    ci_color(string)
    ]
    ;
#delimit cr

*------------------------------------------------------------------------------*
* (0) Defaults and variable parsing
*------------------------------------------------------------------------------*
if "`ci_color'" == "" local ci_color "gs12%60"

tokenize `varlist'
local depvar   `1'
local groupvar `2'
local timevar  `3'
local treatvar `4'

if "`seed'" != "" {
    set seed `seed'
}

*------------------------------------------------------------------------------*
* (1) Run main SDID to get actual series, lambda, and difference
*------------------------------------------------------------------------------*
dis as text ""
dis as text "sdid_event_ci: Step 1 - Running main SDID estimation..."
dis as text ""

* Build sdid_mod options (pass through relevant ones)
local sdid_opts "vce(noinference)"
if `"`covariates'"' != ""      local sdid_opts `"`sdid_opts' covariates(`covariates')"'
if `zeta_lambda' != 1e-6       local sdid_opts `"`sdid_opts' zeta_lambda(`zeta_lambda')"'
if `zeta_omega' != 1e-6        local sdid_opts `"`sdid_opts' zeta_omega(`zeta_omega')"'
if `min_dec' != 1e-5           local sdid_opts `"`sdid_opts' min_dec(`min_dec')"'
if `max_iter' != 1e4           local sdid_opts `"`sdid_opts' max_iter(`max_iter')"'
if `"`unstandardized'"' != ""  local sdid_opts `"`sdid_opts' unstandardized"'
if `"`method'"' != ""          local sdid_opts `"`sdid_opts' method(`method')"'
if `xline' != -0.5             local sdid_opts `"`sdid_opts' xline(`xline')"'
if `alpha' != 30               local sdid_opts `"`sdid_opts' alpha(`alpha')"'
local sdid_opts `"`sdid_opts' graph"'

* Run main estimation (noinference for speed; we do our own permutation)
sdid_mod `varlist' `if' `in', `sdid_opts'

* Store main results
matrix main_lambda = e(lambda)
matrix main_series = e(series)
matrix main_difference = e(difference)
matrix main_omega = e(omega)
local main_ATT = e(ATT)

* Dimensions
local T = rowsof(main_series)
local T_diff = rowsof(main_difference)

* Determine pre-treatment periods from lambda
* Lambda has T rows + 1 extra row (adoption time); pre-treatment = non-missing lambda values
* In the lambda matrix, post-treatment periods have missing values
local T_pre = 0
forval t = 1/`T' {
    local lval = main_lambda[`t', 1]
    if `lval' != . {
        local T_pre = `T_pre' + 1
    }
}
if `T_pre' == 0 local T_pre = `T' - 1

* Calculate Equation 8: difference - weighted pre-treatment baseline
* main_series cols: time, Yco, Ytr (for first adoption)
* main_difference cols: time, Diff (= Ytr - Yco for each time point)
matrix eq8_lambda = main_lambda[1..`T_pre', 1]
matrix eq8_yco = main_series[1..`T_pre', 2]
matrix eq8_ytr = main_series[1..`T_pre', 3]

* Pre-treatment baseline: lambda' * (Ytr - Yco) in pre-period
matrix eq8_diff_pre = eq8_ytr - eq8_yco
matrix eq8_aux = eq8_lambda' * eq8_diff_pre
scalar meanpre_o = eq8_aux[1,1]

* Equation 8 vector: (Ytr_t - Yco_t) - meanpre for all T periods
matrix eq8_vals = J(`T_diff', 1, .)
matrix eq8_time = J(`T_diff', 1, .)
forval t = 1/`T_diff' {
    matrix eq8_time[`t', 1] = main_difference[`t', 1]
    matrix eq8_vals[`t', 1] = main_difference[`t', 2] - meanpre_o
}

*------------------------------------------------------------------------------*
* (2) Identify treatment structure for permutation
*------------------------------------------------------------------------------*
tempvar touse_ev
mark `touse_ev' `if' `in'

tempvar treated_flag ty_ev tyear_ev
qui gen `ty_ev' = `timevar' if `treatvar' == 1
qui bys `groupvar': egen `treated_flag' = max(`treatvar') if `touse_ev'
qui bys `groupvar': egen `tyear_ev' = min(`ty_ev') if `touse_ev'

qui sum `timevar'
local mint_ev = r(min)
qui count if `treated_flag' == 1 & `timevar' == `mint_ev' & `touse_ev'
local n_treated = r(N)
qui count if `treated_flag' == 0 & `timevar' == `mint_ev' & `touse_ev'
local n_control = r(N)

* Save treatment year structure
mkmat `tyear_ev' if `tyear_ev' != . & `timevar' == `mint_ev' & `touse_ev', matrix(ev_tryears)

dis as text ""
dis as text "sdid_event_ci: Step 2 - Permutation CI (`ci_reps' replications)..."
dis as text "  Treated units: `n_treated', Control units: `n_control'"
dis as text ""
dis "----+--- 1 ---+--- 2 ---+--- 3 ---+--- 4 ---+--- 5"

*------------------------------------------------------------------------------*
* (3) Save data to tempfile for permutation loop
*------------------------------------------------------------------------------*
tempfile ev_origdata ev_controldata

qui save `ev_origdata'

* Prepare control-only dataset
qui keep if `touse_ev'
qui keep if `treated_flag' == 0
qui save `ev_controldata'

* Reload
qui use `ev_origdata', clear

*------------------------------------------------------------------------------*
* (4) Permutation loop
*------------------------------------------------------------------------------*
local p = 1
local P = `ci_reps'

* Store permuted Equation 8 vectors in Mata
mata: perm_eq8 = J(`T_diff', `P', .)

while `p' <= `P' {
    
    * Load control-only data
    qui use `ev_controldata', clear
    
    * Randomly select n_treated units as placebo
    tempvar c_rand chooser_ev
    qui gen `c_rand' = rnormal()
    qui bys `groupvar': egen `chooser_ev' = min(`c_rand')
    
    * Rank and pick top n_treated
    tempvar unit_rank placebo_flag placebo_max
    qui egen `unit_rank' = rank(`chooser_ev') if `timevar' == `mint_ev', unique
    qui gen `placebo_flag' = 0
    qui replace `placebo_flag' = 1 if `unit_rank' <= `n_treated' & `timevar' == `mint_ev'
    qui bys `groupvar': egen `placebo_max' = max(`placebo_flag')
    
    * Assign treatment years round-robin
    qui levelsof `groupvar' if `placebo_max' == 1 & `timevar' == `mint_ev', local(placebo_ids)
    tempvar assigned_tyear
    qui gen `assigned_tyear' = .
    local pi = 1
    foreach pid of local placebo_ids {
        local tyear_idx = mod(`pi' - 1, `n_treated') + 1
        local assigned_yr = ev_tryears[`tyear_idx', 1]
        qui replace `assigned_tyear' = `assigned_yr' if `groupvar' == `pid'
        local ++pi
    }
    
    * Set treatment variable
    qui replace `treatvar' = 0
    qui replace `treatvar' = 1 if `timevar' >= `assigned_tyear' & `assigned_tyear' != .
    
    * Run sdid_mod (noinference, quiet)
    local rc = 0
    cap noisily qui sdid_mod `depvar' `groupvar' `timevar' `treatvar', ///
        vce(noinference) graph ///
        zeta_lambda(`zeta_lambda') zeta_omega(`zeta_omega') ///
        min_dec(`min_dec') max_iter(`max_iter') ///
        xline(`xline') alpha(`alpha')
    local rc = _rc
    
    if `rc' == 0 {
        * Compute permuted Equation 8
        matrix p_lambda = e(lambda)
        matrix p_series = e(series)
        matrix p_diff   = e(difference)
        
        local p_T = rowsof(p_series)
        local p_Tdiff = rowsof(p_diff)
        
        * Determine pre-treatment periods for this permutation
        local p_Tpre = 0
        forval t = 1/`p_T' {
            local lv = p_lambda[`t', 1]
            if `lv' != . {
                local p_Tpre = `p_Tpre' + 1
            }
        }
        if `p_Tpre' == 0 local p_Tpre = `p_T' - 1
        
        * Calculate permuted baseline
        if `p_Tpre' > 0 & `p_Tdiff' == `T_diff' {
            matrix p_lam_pre = p_lambda[1..`p_Tpre', 1]
            matrix p_yco_pre = p_series[1..`p_Tpre', 2]
            matrix p_ytr_pre = p_series[1..`p_Tpre', 3]
            matrix p_diff_pre = p_ytr_pre - p_yco_pre
            matrix p_aux = p_lam_pre' * p_diff_pre
            local p_meanpre = p_aux[1,1]
            
            * Permuted Equation 8 vector
            forval t = 1/`p_Tdiff' {
                local p_eq8_val = p_diff[`t', 2] - `p_meanpre'
                mata: perm_eq8[`t', `p'] = `p_eq8_val'
            }
            
            display in smcl "." _continue
            if mod(`p', 50) == 0 dis "     `p'"
            local ++p
        }
        else {
            * Dimension mismatch, skip
            display in smcl "x" _continue
        }
    }
    else {
        display in smcl "x" _continue
    }
}

dis ""
dis as text "Permutation replications complete."

*------------------------------------------------------------------------------*
* (5) Reload original data
*------------------------------------------------------------------------------*
qui use `ev_origdata', clear

*------------------------------------------------------------------------------*
* (6) Calculate SD and CI
*------------------------------------------------------------------------------*
local ci_alpha = 1 - `ci_level'/100
local z_crit = invnormal(1 - `ci_alpha'/2)

mata {
    sd_eq8 = J(`T_diff', 1, .)
    for (t=1; t<=`T_diff'; t++) {
        row = select(perm_eq8[t, .], perm_eq8[t, .] :!= .)
        if (cols(row) > 1) sd_eq8[t] = sqrt(variance(vec(row)))
        else sd_eq8[t] = 0
    }
    st_matrix("sd_eq8", sd_eq8)
}

matrix eq8_lo = J(`T_diff', 1, .)
matrix eq8_hi = J(`T_diff', 1, .)

forval t = 1/`T_diff' {
    matrix eq8_lo[`t', 1] = eq8_vals[`t', 1] - `z_crit' * sd_eq8[`t', 1]
    matrix eq8_hi[`t', 1] = eq8_vals[`t', 1] + `z_crit' * sd_eq8[`t', 1]
}

*------------------------------------------------------------------------------*
* (7) Generate event-study plot
*------------------------------------------------------------------------------*
tempvar ev_time ev_point ev_lo ev_hi

qui gen `ev_time'  = .
qui gen `ev_point' = .
qui gen `ev_lo'    = .
qui gen `ev_hi'    = .

forval t = 1/`T_diff' {
    qui replace `ev_time'  = eq8_time[`t', 1] in `t'
    qui replace `ev_point' = eq8_vals[`t', 1] in `t'
    qui replace `ev_lo'    = eq8_lo[`t', 1]   in `t'
    qui replace `ev_hi'    = eq8_hi[`t', 1]   in `t'
}

* Build xlabel
local ev_xlabs ""
forval t = 1/`T_diff' {
    local tv = eq8_time[`t', 1]
    local ev_xlabs `ev_xlabs' `tv'
}

#delimit ;
twoway (rarea `ev_hi' `ev_lo' `ev_time', fcolor(`ci_color') lwidth(none))
       (line `ev_point' `ev_time', lcolor(blue) lwidth(medthick))
       ,
       xline(`xline', lc(black) lp(solid))
       yline(0, lc(red) lp(shortdash))
       xlabel(`ev_xlabs')
       ytitle("Treatment Effect")
       xtitle("")
       legend(order(2 "Point Estimate" 1 "`ci_level'% CI") pos(12) col(2))
       `g2_opt' name(g_event_ci, replace)
;
#delimit cr

* Export if requested
if length(`"`graph_export'"') != 0 {
    _graph_Name_ev `graph_export'
    local gstub = r(gstub)
    local suffix = r(suffix)
    
    if "`gstub'" == "." local gstub
    if "`suffix'" == "." local suffix
    
    if "`suffix'" == ".gph" {
        graph save "`gstub'event_ci`suffix'", replace
    }
    else {
        graph export "`gstub'event_ci`suffix'", replace
    }
}

*------------------------------------------------------------------------------*
* (8) Return results
*------------------------------------------------------------------------------*
ereturn clear
ereturn scalar ATT = `main_ATT'
ereturn scalar meanpre = meanpre_o
ereturn scalar ci_reps = `ci_reps'
ereturn scalar ci_level = `ci_level'
ereturn matrix eq8_vals eq8_vals
ereturn matrix eq8_time eq8_time
ereturn matrix eq8_lo eq8_lo
ereturn matrix eq8_hi eq8_hi
ereturn matrix sd_eq8 sd_eq8
ereturn matrix lambda main_lambda
ereturn matrix omega main_omega

ereturn local cmd "sdid_event_ci"
ereturn local title "SDID Event-Study with Permutation CI"

dis as text ""
dis as text "SDID Event-Study with Permutation-based CI"
dis as text ""
dis as text "  ATT estimate:    " as result %9.5f `main_ATT'
dis as text "  Pre-period mean: " as result %9.5f meanpre_o
dis as text "  CI replications: " as result `ci_reps'
dis as text "  CI level:        " as result "`ci_level'%"
dis as text ""

end

*------------------------------------------------------------------------------*
* Subroutine: _graph_Name_ev
*------------------------------------------------------------------------------*
cap program drop _graph_Name_ev
program define _graph_Name_ev, rclass
    syntax [anything] [, *]
    
    local valid_X=inlist("`options'", ".ps", ".eps", ".svg", ".wmf", ".emf", ".pdf", ".png", ".tif", ".gph")
    if (`valid_X'==0) {
        dis as error "When specifying graph export, export format must be a valid type."
        dis as error "Please specify a valid export type (.eps, .ps, .pdf, and so forth)"
        exit 198
    }

    return local gstub  `anything'
    return local suffix `options'
end
