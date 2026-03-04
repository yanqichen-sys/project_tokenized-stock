clear

// Args: project_root input_file output(result)_file_path target_varlist treated_date_var w1 w2
args project_root input_file output_file_path target_varlist treated_date_var w1 w2

if "`project_root'" != "" {
    cd "`project_root'"
	adopath + "`project_root'/stata/ado" // Register ADO folder
}

capture confirm dir "`output_file_path'"
if _rc {
	di "Output folder not found. Creating: `output_file_path'"
	mkdir "`output_file_path'"
}


use "`input_file'", clear

if "`target_varlist'" == "all" {
    ds, has(type numeric)
    local n_varlist `r(varlist)'
	unab drop_vars : *date* *day* tokenized_* nontokenized_d* tic_num treated_post cohort
	local target_varlist : list target_varlist - drop_varlist
}

local xline = `w1' +0.5

foreach i in varlist `target_varlist'{

	reghdfe `i' tokenized_d*, absorb(tic_num#cohort day#cohort) vce(cluster tic_num) nocons
	coefplot, keep(tokenized_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("`i'")
	graph export "`output_file_path'/`treated_date_var'-`i'_`w1'_`w2'-1.pdf", replace

	coefplot_2lines if cohort==`i', 
        y_var(`regressor') w1(`w1') w2(`w2') ///
        title("`i'") plotname("`i'") ///
		fe("tic_num#cohort") cluster("tic_num") nolegend
	graph export "`output_file_path'/`treated_date_var'-`i'_`w1'_`w2'-2.pdf", replace


	reghdfe `i' treated_post, absorb(tic_num#cohort day#cohort) vce(cluster tic_num date) nocons
	esttab using "`output_file_path'/`treated_date_var'-`i'_`w1'_`w2'.tex", replace
}
