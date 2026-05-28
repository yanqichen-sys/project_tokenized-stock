*! sdid_mod_ci: SDID with permutation-based confidence intervals for trend plots
*! Version 1.1.0 May 25, 2026
*! Based on sdid_mod.ado and Clarke et al (2023) Section 4.4 permutation procedure
*! Description: Wrapper around sdid_mod that adds permutation-based confidence intervals
*!   to both the treated and control series lines in the trend graph.
*!   Reference: https://www.statalist.org/forums/forum/general-stata-discussion/general/1720081

/*
Usage:
    sdid_mod_ci depvar groupvar timevar treatvar, vce(noinference|bootstrap|placebo|jackknife)
        [ci_reps(integer 50) ci_level(integer 95) ci_color_co(string) ci_color_tr(string)
         seed(integer) graph graph_export(string, .suffix) 
         control_legend(string) treated_legend(string) xline(real)
         g2_opt(string) alpha(real) ... all other sdid_mod options]

Fix in v1.1: Replaced nested preserve/restore with tempfile-based approach to avoid
    "already preserved" (r(621)) error caused by sdid_mod's internal preserve/restore.
*/

program sdid_mod_ci, eclass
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
    ci_color_co(string)
    ci_color_tr(string)
    ]
    ;
#delimit cr

*------------------------------------------------------------------------------*
* (0) Set defaults for CI options
*------------------------------------------------------------------------------*
if "`ci_color_co'" == "" local ci_color_co "blue%20"
if "`ci_color_tr'" == "" local ci_color_tr "red%20"
if "`control_legend'" == "" local control_legend "Control"
if "`treated_legend'" == "" local treated_legend "Treated"

* Parse the 4 variables
tokenize `varlist'
local depvar   `1'
local groupvar `2'
local timevar  `3'
local treatvar `4'

* Set seed if specified
if "`seed'" != "" {
    set seed `seed'
}

*------------------------------------------------------------------------------*
* (1) Run the main sdid_mod to get the actual series
*------------------------------------------------------------------------------*
dis as text ""
dis as text "Step 1: Running main SDID estimation..."
dis as text ""

* Build the option string for sdid_mod (pass through all relevant options)
local sdid_opts "vce(`vce')"
if "`seed'" != ""              local sdid_opts `"`sdid_opts' seed(`seed')"'
if `reps' != 50               local sdid_opts `"`sdid_opts' reps(`reps')"'
if `"`covariates'"' != ""      local sdid_opts `"`sdid_opts' covariates(`covariates')"'
if `zeta_lambda' != 1e-6       local sdid_opts `"`sdid_opts' zeta_lambda(`zeta_lambda')"'
if `zeta_omega' != 1e-6        local sdid_opts `"`sdid_opts' zeta_omega(`zeta_omega')"'
if `min_dec' != 1e-5           local sdid_opts `"`sdid_opts' min_dec(`min_dec')"'
if `max_iter' != 1e4           local sdid_opts `"`sdid_opts' max_iter(`max_iter')"'
if `level' != 95               local sdid_opts `"`sdid_opts' level(`level')"'
if `"`unstandardized'"' != ""  local sdid_opts `"`sdid_opts' unstandardized"'
if `"`method'"' != ""          local sdid_opts `"`sdid_opts' method(`method')"'
if `xline' != -0.5             local sdid_opts `"`sdid_opts' xline(`xline')"'
if `alpha' != 30               local sdid_opts `"`sdid_opts' alpha(`alpha')"'
local sdid_opts `"`sdid_opts' graph"'

* Run main estimation
sdid_mod `varlist' `if' `in', `sdid_opts' control_legend("`control_legend'") treated_legend("`treated_legend'")

* Store the main results
matrix main_series = e(series)
matrix main_lambda = e(lambda)
matrix main_omega  = e(omega)
matrix main_tau    = e(tau)
local main_ATT = e(ATT)
local main_se  = e(se)

* Get dimensions
local T = rowsof(main_series)
local ncols_series = colsof(main_series)
local nadop = (`ncols_series' - 1) / 2

* Extract time vector and series for first adoption
matrix ci_time = main_series[1..`T', 1]
matrix ci_yco  = main_series[1..`T', 2]
matrix ci_ytr  = main_series[1..`T', 3]

*------------------------------------------------------------------------------*
* (2) Identify treatment structure for permutation
*------------------------------------------------------------------------------*
tempvar touse_ci
mark `touse_ci' `if' `in'

tempvar treated_flag ty_ci tyear_ci
qui gen `ty_ci' = `timevar' if `treatvar' == 1
qui bys `groupvar': egen `treated_flag' = max(`treatvar') if `touse_ci'
qui bys `groupvar': egen `tyear_ci' = min(`ty_ci') if `touse_ci'

* Count treated units
qui sum `timevar'
local mint_ci = r(min)
qui count if `treated_flag' == 1 & `timevar' == `mint_ci' & `touse_ci'
local n_treated = r(N)

* Count control units
qui count if `treated_flag' == 0 & `timevar' == `mint_ci' & `touse_ci'
local n_control = r(N)

* Get treatment timing(s)
qui levelsof `tyear_ci', local(treat_times)
local n_treat_times: word count `treat_times'

* Save treatment year structure (for assigning placebos)
mkmat `tyear_ci' if `tyear_ci' != . & `timevar' == `mint_ci' & `touse_ci', matrix(ci_tryears)

dis as text ""
dis as text "Step 2: Permutation-based CI estimation (`ci_reps' replications)..."
dis as text "  Treated units: `n_treated', Control units: `n_control'"
dis as text "  Treatment time(s): `treat_times'"
dis as text ""
dis "----+--- 1 ---+--- 2 ---+--- 3 ---+--- 4 ---+--- 5"

*------------------------------------------------------------------------------*
* (3) Save data to tempfile, use tempfile reload for each permutation
*     This avoids nested preserve/restore conflict with sdid_mod internals
*------------------------------------------------------------------------------*
* Save the current dataset (controls only) to a tempfile
* We prepare the control-only dataset once
tempfile ci_origdata ci_controldata

* Save full data
qui save `ci_origdata'

* Prepare control-only dataset
qui keep if `touse_ci'
qui keep if `treated_flag' == 0
qui save `ci_controldata'

* Reload full data
qui use `ci_origdata', clear

local p = 1
local P = `ci_reps'

* Initialize Mata storage for permuted series
mata: perm_yco = J(`T', `P', .)
mata: perm_ytr = J(`T', `P', .)

*------------------------------------------------------------------------------*
* (4) Permutation loop (tempfile-based, no nested preserve)
*------------------------------------------------------------------------------*
while `p' <= `P' {
    
    * Load control-only data fresh each iteration
    qui use `ci_controldata', clear
    
    * Randomly select `n_treated' units as placebo treated
    * Generate one random number per unit
    tempvar c_rand chooser_ci
    qui gen `c_rand' = rnormal()
    qui bys `groupvar': egen `chooser_ci' = min(`c_rand')
    
    * Rank units and pick top n_treated as placebo treated
    * We do this without nested preserve: create ranking in-place
    tempvar unit_rank placebo_flag
    qui egen `unit_rank' = rank(`chooser_ci') if `timevar' == `mint_ci', unique
    qui gen `placebo_flag' = 0
    qui replace `placebo_flag' = 1 if `unit_rank' <= `n_treated' & `timevar' == `mint_ci'
    
    * Spread placebo_flag to all time periods for selected units
    tempvar placebo_max
    qui bys `groupvar': egen `placebo_max' = max(`placebo_flag')
    
    * Assign treatment years round-robin from ci_tryears
    * First get the list of placebo unit IDs
    qui levelsof `groupvar' if `placebo_max' == 1 & `timevar' == `mint_ci', local(placebo_ids)
    
    * Create assigned treatment year variable
    tempvar assigned_tyear
    qui gen `assigned_tyear' = .
    local pi = 1
    foreach pid of local placebo_ids {
        local tyear_idx = mod(`pi' - 1, `n_treated') + 1
        local assigned_yr = ci_tryears[`tyear_idx', 1]
        qui replace `assigned_tyear' = `assigned_yr' if `groupvar' == `pid'
        local ++pi
    }
    
    * Set treatment variable
    qui replace `treatvar' = 0
    qui replace `treatvar' = 1 if `timevar' >= `assigned_tyear' & `assigned_tyear' != .
    
    * Run sdid_mod with noinference (fast)
    local rc = 0
    cap noisily qui sdid_mod `depvar' `groupvar' `timevar' `treatvar', ///
        vce(noinference) graph ///
        zeta_lambda(`zeta_lambda') zeta_omega(`zeta_omega') ///
        min_dec(`min_dec') max_iter(`max_iter') ///
        xline(`xline') alpha(`alpha') ///
        control_legend("`control_legend'") treated_legend("`treated_legend'")
    local rc = _rc
    
    if `rc' == 0 {
        * Extract permuted series
        matrix perm_s = e(series)
        local perm_T = rowsof(perm_s)
        
        * Store in Mata
        if `perm_T' == `T' {
            mata: perm_yco[., `p'] = st_matrix("perm_s")[., 2]
            mata: perm_ytr[., `p'] = st_matrix("perm_s")[., 3]
        }
        else {
            local min_T = min(`T', `perm_T')
            mata: perm_yco[1::`min_T', `p'] = st_matrix("perm_s")[1::`min_T', 2]
            mata: perm_ytr[1::`min_T', `p'] = st_matrix("perm_s")[1::`min_T', 3]
        }
        
        display in smcl "." _continue
        if mod(`p', 50) == 0 dis "     `p'"
        local ++p
    }
    else {
        * If sdid_mod fails for this permutation, skip and retry
        display in smcl "x" _continue
    }
}

dis ""
dis as text "Permutation replications complete."

*------------------------------------------------------------------------------*
* (5) Reload original data
*------------------------------------------------------------------------------*
qui use `ci_origdata', clear

*------------------------------------------------------------------------------*
* (6) Calculate standard deviations and confidence intervals
*------------------------------------------------------------------------------*
local ci_alpha = 1 - `ci_level'/100
local z_crit = invnormal(1 - `ci_alpha'/2)

* Calculate row-wise SD in Mata
mata {
    sd_yco = J(`T', 1, .)
    sd_ytr = J(`T', 1, .)
    for (t=1; t<=`T'; t++) {
        row_co = select(perm_yco[t, .], perm_yco[t, .] :!= .)
        row_tr = select(perm_ytr[t, .], perm_ytr[t, .] :!= .)
        if (cols(row_co) > 1) sd_yco[t] = sqrt(variance(vec(row_co)))
        else sd_yco[t] = 0
        if (cols(row_tr) > 1) sd_ytr[t] = sqrt(variance(vec(row_tr)))
        else sd_ytr[t] = 0
    }
    st_matrix("sd_yco", sd_yco)
    st_matrix("sd_ytr", sd_ytr)
}

* Build CI matrices
matrix ci_yco_lo = J(`T', 1, .)
matrix ci_yco_hi = J(`T', 1, .)
matrix ci_ytr_lo = J(`T', 1, .)
matrix ci_ytr_hi = J(`T', 1, .)

forval t = 1/`T' {
    matrix ci_yco_lo[`t', 1] = ci_yco[`t', 1] - `z_crit' * sd_yco[`t', 1]
    matrix ci_yco_hi[`t', 1] = ci_yco[`t', 1] + `z_crit' * sd_yco[`t', 1]
    matrix ci_ytr_lo[`t', 1] = ci_ytr[`t', 1] - `z_crit' * sd_ytr[`t', 1]
    matrix ci_ytr_hi[`t', 1] = ci_ytr[`t', 1] + `z_crit' * sd_ytr[`t', 1]
}

*------------------------------------------------------------------------------*
* (7) Generate the graph with confidence intervals
*------------------------------------------------------------------------------*
if length("`graph'") != 0 {
    
    * Create temporary variables for plotting
    tempvar plot_time plot_yco plot_ytr plot_yco_lo plot_yco_hi plot_ytr_lo plot_ytr_hi
    
    qui gen `plot_time'   = .
    qui gen `plot_yco'    = .
    qui gen `plot_ytr'    = .
    qui gen `plot_yco_lo' = .
    qui gen `plot_yco_hi' = .
    qui gen `plot_ytr_lo' = .
    qui gen `plot_ytr_hi' = .
    
    forval t = 1/`T' {
        qui replace `plot_time'   = ci_time[`t', 1]   in `t'
        qui replace `plot_yco'    = ci_yco[`t', 1]    in `t'
        qui replace `plot_ytr'    = ci_ytr[`t', 1]    in `t'
        qui replace `plot_yco_lo' = ci_yco_lo[`t', 1] in `t'
        qui replace `plot_yco_hi' = ci_yco_hi[`t', 1] in `t'
        qui replace `plot_ytr_lo' = ci_ytr_lo[`t', 1] in `t'
        qui replace `plot_ytr_hi' = ci_ytr_hi[`t', 1] in `t'
    }
    
    * Build xlabel from time values
    local ttime_labs ""
    forval t = 1/`T' {
        local tv = ci_time[`t', 1]
        local ttime_labs `ttime_labs' `tv'
    }
    
    * Construct the graph
    #delimit ;
    twoway (rarea `plot_yco_hi' `plot_yco_lo' `plot_time', 
                fcolor(`ci_color_co') lwidth(none))
           (rarea `plot_ytr_hi' `plot_ytr_lo' `plot_time', 
                fcolor(`ci_color_tr') lwidth(none))
           (line `plot_yco' `plot_time', lp(dash) lcolor(blue))
           (line `plot_ytr' `plot_time', lp(solid) lcolor(red))
           ,
           xline(`xline')
           xlabel(`ttime_labs')
           legend(order(3 "`control_legend'" 4 "`treated_legend'" 
                        1 "`control_legend' `ci_level'% CI" 
                        2 "`treated_legend' `ci_level'% CI") 
                  pos(12) col(2))
           `g2_opt' name(g2_ci, replace)
    ;
    #delimit cr
    
    * Export if requested
    if length(`"`graph_export'"') != 0 {
        _graph_Name_ci `graph_export'
        local gstub = r(gstub)
        local suffix = r(suffix)
        
        if "`gstub'" == "." local gstub
        if "`suffix'" == "." local suffix
        
        if "`suffix'" == ".gph" {
            graph save "`gstub'trends_ci`suffix'", replace
        }
        else {
            graph export "`gstub'trends_ci`suffix'", replace
        }
    }
}

*------------------------------------------------------------------------------*
* (8) Return results
*------------------------------------------------------------------------------*
ereturn clear
ereturn scalar ATT = `main_ATT'
ereturn scalar se  = `main_se'
ereturn scalar ci_reps = `ci_reps'
ereturn scalar ci_level = `ci_level'
ereturn matrix series main_series
ereturn matrix lambda main_lambda
ereturn matrix omega  main_omega
ereturn matrix tau    main_tau
ereturn matrix sd_yco sd_yco
ereturn matrix sd_ytr sd_ytr
ereturn matrix ci_yco_lo ci_yco_lo
ereturn matrix ci_yco_hi ci_yco_hi
ereturn matrix ci_ytr_lo ci_ytr_lo
ereturn matrix ci_ytr_hi ci_ytr_hi

ereturn local cmd "sdid_mod_ci"
ereturn local title "Synthetic Difference-in-Differences with Permutation CI"

dis as text ""
dis as text "Synthetic Difference-in-Differences with Permutation-based CI"
dis as text ""
dis as text "  ATT estimate:     " as result %9.5f `main_ATT'
dis as text "  Std. Err. (main): " as result %9.5f `main_se'
dis as text "  CI replications:  " as result `ci_reps'
dis as text "  CI level:         " as result "`ci_level'%"
dis as text ""

end

*------------------------------------------------------------------------------*
* Subroutine: _graph_Name_ci
*------------------------------------------------------------------------------*
cap program drop _graph_Name_ci
program define _graph_Name_ci, rclass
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
