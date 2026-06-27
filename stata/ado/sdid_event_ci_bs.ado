*! sdid_event_ci_bs: SDID Event-Study Plot with Bootstrap-Based Confidence Intervals
*! Version 1.0.0 June 14, 2026
*! Based on Clarke et al (2023) Section 4.4, Equation (8), Algorithm 2 (Bootstrap)
*! Reference: IZA DP No. 15907 - Synthetic Difference-in-Differences Estimation
*!
*! Description: Produces an event-study style plot showing the dynamic treatment effect
*!   path from SDID (Ytr_t - Yco_t - baseline) with block-bootstrap CI bands.
*!   Uses clustered bootstrap (resampling units with replacement) following Algorithm 2.

/*
Usage:
    sdid_event_ci_bs depvar groupvar timevar treatvar [if] [in], vce(string)
        [ci_reps(integer 50) ci_level(integer 95) ci_color(string)
         seed(integer) reps(integer) covariates(string)
         zeta_lambda(real) zeta_omega(real) min_dec(real) max_iter(real)
         method(string) xline(real) g2_opt(string) graph_export(string, .suffix)]

CI-specific options:
    ci_reps(integer 50)   - Number of bootstrap replications for CI (default: 50)
    ci_level(integer 95)  - Confidence level (default: 95)
    ci_color(string)      - Color for CI band (default: "gs12%60")

Method (Block Bootstrap):
    1. Run SDID on original data → get Equation (8) point estimates
    2. For b = 1..B:
       a. Resample units with replacement (block bootstrap, keeping all time periods)
       b. If resample has both treated and control units, re-run SDID
       c. Compute Equation (8) for the resampled data
    3. For each time t, SD across bootstrap resamples → SE_t
    4. CI = point estimate ± z_{α/2} × SE_t
*/

program sdid_event_ci_bs, eclass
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
dis as text "sdid_event_ci_bs: Step 1 - Running main SDID estimation..."
dis as text ""

* Build pure estimation options (perfectly aligned for both main and bootstrap)
    local bs_opts "vce(noinference)"
    if `"`covariates'"' != ""      local bs_opts `"`bs_opts' covariates(`covariates')"'
    if `zeta_lambda' != 1e-6       local bs_opts `"`bs_opts' zeta_lambda(`zeta_lambda')"'
    if `zeta_omega' != 1e-6        local bs_opts `"`bs_opts' zeta_omega(`zeta_omega')"'
    if `min_dec' != 1e-5           local bs_opts `"`bs_opts' min_dec(`min_dec')"'
    if `max_iter' != 1e4           local bs_opts `"`bs_opts' max_iter(`max_iter')"'
    if `"`unstandardized'"' != ""  local bs_opts `"`bs_opts' unstandardized"'
    if `"`method'"' != ""          local bs_opts `"`bs_opts' method(`method')"'

    * Build graphical options for the single main estimation only
    local main_opts "`bs_opts' graph"
    if `xline' != -0.5             local main_opts `"`main_opts' xline(`xline')"'
    if `alpha' != 30               local main_opts `"`main_opts' alpha(`alpha')"'
    if "`g1on'" != ""              local main_opts `"`main_opts' g1on"'
    if `"`g1_opt'"' != ""          local main_opts `"`main_opts' g1_opt(`g1_opt')"'
    if `"`g2_opt'"' != ""          local main_opts `"`main_opts' g2_opt(`g2_opt')"'

    * Run main estimation
    sdid_mod `varlist' `if' `in', `main_opts'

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
local T_pre = 0
forval t = 1/`T' {
    local lval = main_lambda[`t', 1]
    if `lval' != . {
        local T_pre = `T_pre' + 1
    }
}
if `T_pre' == 0 local T_pre = `T' - 1

* Calculate Equation 8 for original data
matrix eq8_lambda = main_lambda[1..`T_pre', 1]
matrix eq8_yco = main_series[1..`T_pre', 2]
matrix eq8_ytr = main_series[1..`T_pre', 3]
matrix eq8_diff_pre = eq8_ytr - eq8_yco
matrix eq8_aux = eq8_lambda' * eq8_diff_pre
scalar meanpre_o = eq8_aux[1,1]

* Equation 8 vector for all T periods
matrix eq8_vals = J(`T_diff', 1, .)
matrix eq8_time = J(`T_diff', 1, .)
forval t = 1/`T_diff' {
    matrix eq8_time[`t', 1] = main_difference[`t', 1]
    matrix eq8_vals[`t', 1] = main_difference[`t', 2] - meanpre_o
}

*------------------------------------------------------------------------------*
* (2) Prepare for bootstrap
*------------------------------------------------------------------------------*
tempvar touse_bs
mark `touse_bs' `if' `in'

tempvar treated_flag ty_bs tyear_bs
qui gen `ty_bs' = `timevar' if `treatvar' == 1
qui bys `groupvar': egen `treated_flag' = max(`treatvar') if `touse_bs'
qui bys `groupvar': egen `tyear_bs' = min(`ty_bs') if `touse_bs'

dis as text ""
dis as text "sdid_event_ci_bs: Step 2 - Block Bootstrap CI (`ci_reps' replications)..."
dis as text ""
dis "----+--- 1 ---+--- 2 ---+--- 3 ---+--- 4 ---+--- 5"

*------------------------------------------------------------------------------*
* (3) Save data to tempfile for bootstrap loop
*------------------------------------------------------------------------------*
tempfile bs_origdata

qui save `bs_origdata'

*------------------------------------------------------------------------------*
* (4) Bootstrap loop
*------------------------------------------------------------------------------*
local b = 1
local B = `ci_reps'

* Store bootstrapped Equation 8 vectors in Mata
mata: bs_eq8 = J(`T_diff', `B', .)

while `b' <= `B' {
    
    * Reload original data
    qui use `bs_origdata', clear
    
    * Keep estimation sample
    qui keep if `touse_bs'
    
    * Block bootstrap: resample units with replacement
    * Keep only needed variables to speed up
    keep `depvar' `groupvar' `timevar' `treatvar' `treated_flag' `tyear_bs'
    
    tempvar bsID
    bsample, cluster(`groupvar') idcluster(`bsID')
    
    * Check that bootstrap sample has both treated and control units
    qui count if `treated_flag' == 0
    local r1 = r(N)
    qui count if `treated_flag' == 1
    local r2 = r(N)
    
    if (`r1' == 0 | `r2' == 0) {
        display as text ""
        display as text "Warning: Bootstrap iteration `b' failed! The resample lacks either treated or control units."
        display as text "Exiting ado gracefully without error."
        qui use `bs_origdata', clear
        exit 0
    }
    
    * Run sdid_mod on bootstrapped data using the new cluster ID
    * Run sdid_mod on bootstrapped data using the new cluster ID

    * for q2: 
    * original: zeta=1e-6 instead of (yNtr*yTpost)^(1/4) --> failure --> selection issue
    local rc = 0
    cap noisily qui sdid_mod `depvar' `bsID' `timevar' `treatvar', `bs_opts'
    local rc = _rc
    
    if `rc' == 0 {
        * Compute bootstrapped Equation 8
        matrix b_lambda = e(lambda)
        matrix b_series = e(series)
        matrix b_diff   = e(difference)

        * q2:
        * re-calculate pre-periods -> inconsistency
        local b_T = rowsof(b_series)
        local b_Tdiff = rowsof(b_diff)
        
        * Calculate bootstrapped baseline using FIXED global pre-period (`T_pre`)
        * Calculate bootstrapped baseline using FIXED global pre-period (`T_pre`)
        if `T_pre' > 0 & `b_Tdiff' == `T_diff' {
            matrix b_lam_pre = b_lambda[1..`T_pre', 1]
            
            * Re-normalize lambda weights in the fixed window to mathematically guarantee they sum to 1
            * (Using native Stata matrix algebra to avoid Mata parsing errors in loops)
            matrix sum_vec = J(1, `T_pre', 1)
            matrix sum_mat = sum_vec * b_lam_pre
            local lam_sum = sum_mat[1,1]
            
            if `lam_sum' > 0 {
                matrix b_lam_pre = b_lam_pre / `lam_sum'
            }
            else {
                matrix b_lam_pre = J(`T_pre', 1, 1/`T_pre')
            }
            
            matrix b_yco_pre = b_series[1..`T_pre', 2]
            matrix b_ytr_pre = b_series[1..`T_pre', 3]
            matrix b_diff_pre = b_ytr_pre - b_yco_pre
            matrix b_aux = b_lam_pre' * b_diff_pre
            local b_meanpre = b_aux[1,1]
            
            * Bootstrapped Equation 8 vector
            forval t = 1/`b_Tdiff' {
                local b_eq8_val = b_diff[`t', 2] - `b_meanpre'
                mata: bs_eq8[`t', `b'] = `b_eq8_val'
            }
            
            display in smcl "." _continue
            if mod(`b', 50) == 0 dis "     `b'"
            local ++b
        }
        else {
            display as text ""
            display as text "Warning: Bootstrap iteration `b' failed due to time dimension mismatch in the resample."
            display as text "Exiting ado gracefully without error."
            qui use `bs_origdata', clear
            exit 0
        }
    }
    else {
        display as text ""
        display as text "Warning: Bootstrap iteration `b' failed to converge (rc = `rc')."
        display as text "Exiting ado gracefully without error."
        qui use `bs_origdata', clear
        exit 0
    }
}

dis ""
dis as text "Bootstrap replications complete."

*------------------------------------------------------------------------------*
* (5) Reload original data
*------------------------------------------------------------------------------*
qui use `bs_origdata', clear

*------------------------------------------------------------------------------*
* (6) Calculate SD and CI
*------------------------------------------------------------------------------*
*------------------------------------------------------------------------------*
* (6) Calculate SD and CI
*------------------------------------------------------------------------------*
local ci_alpha = 1 - `ci_level'/100
local z_crit = invnormal(1 - `ci_alpha'/2)

mata: sd_eq8 = J(`T_diff', 1, .)

forval t = 1/`T_diff' {
    mata: sd_eq8[`t'] = sqrt(variance(vec(bs_eq8[`t', .])))
}

mata: st_matrix("sd_eq8", sd_eq8)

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
       legend(order(2 "Point Estimate" 1 "`ci_level'% CI (Bootstrap)") pos(12) col(2))
       `g2_opt' name(g_event_ci_bs, replace)
;
#delimit cr

* Export if requested
if length(`"`graph_export'"') != 0 {
    _graph_Name_ev_bs `graph_export'
    local gstub = r(gstub)
    local suffix = r(suffix)
    
    if "`gstub'" == "." local gstub
    if "`suffix'" == "." local suffix
    
    if "`suffix'" == ".gph" {
        graph save "`gstub'event_ci_bs`suffix'", replace
    }
    else {
        graph export "`gstub'event_ci_bs`suffix'", replace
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

ereturn local cmd "sdid_event_ci_bs"
ereturn local title "SDID Event-Study with Bootstrap CI"

dis as text ""
dis as text "SDID Event-Study with Block Bootstrap CI"
dis as text ""
dis as text "  ATT estimate:    " as result %9.5f `main_ATT'
dis as text "  Pre-period mean: " as result %9.5f meanpre_o
dis as text "  CI replications: " as result `ci_reps'
dis as text "  CI level:        " as result "`ci_level'%"
dis as text ""

end

*------------------------------------------------------------------------------*
* Subroutine: _graph_Name_ev_bs
*------------------------------------------------------------------------------*
cap program drop _graph_Name_ev_bs
program define _graph_Name_ev_bs, rclass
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
