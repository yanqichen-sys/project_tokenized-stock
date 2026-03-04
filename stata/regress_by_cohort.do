clear all
discard // Clear ADO cache

// Args: 1=root 2=input 3=output 4=treatment_date 5=w1 6=w2 7=y_var
args project_root input_file output_file_path treated_date_var w1 w2 regressor

if "`project_root'" != "" {
    cd "`project_root'"
    adopath + "`project_root'/stata/ado" // Register ADO folder
}

use "`input_file'", clear

levelsof cohort, local(cohorts)
local xline = `w1' + 0.5
local j = 1

local graphnames_1line ""
local graphnames_2lines ""

foreach i in `cohorts' {
    quietly count if cohort==`i' & tokenized_d16==1
    local n = r(N)
    if `n' <= 10 continue
    quietly count if cohort==`i' & nontokenized_d16==1
    local m = r(N)

    dis _n
    dis "treatment_date=`i', size of treated group = `n', size of control group = `m'"

    // --- Plot 1: Single Line (Original Logic) ---
    reghdfe `regressor' tokenized_d* if cohort==`i', ///
        absorb(tic_num#cohort day#cohort) vce(cluster tic_num) nocons
        
    coefplot, keep(tokenized_d*) omit levels(95) ///
        xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) ///
        title("`i', `n'") name("plot`j'", replace) nodraw
        
    local graphnames_1line "`graphnames_1line' plot`j'"

    // --- Plot 2: Dual Line (Using robust ADO) ---
    // Define title here for flexibility

    // Call function "plot_2lines"
    coefplot_2lines if cohort==`i', ///
        y_var(`regressor') w1(`w1') w2(`w2') ///
        title("`i', `n'") plotname("plot`j'_2lines") nolegend

    local graphnames_2lines "`graphnames_2lines' plot`j'_2lines"
    local j = `j' + 1
}

// Export Results
if "`graphnames_1line'" != "" {
    graph combine `graphnames_1line'
    graph export "`output_file_path'/bycohort_`treated_date_var'-`regressor'_`w1'_`w2'.pdf", replace
}

if "`graphnames_2lines'" != "" {
    graph combine `graphnames_2lines'
    graph export "`output_file_path'/bycohort_2lines_`treated_date_var'-`regressor'_`w1'_`w2'.pdf", replace
}
