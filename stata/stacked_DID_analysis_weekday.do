clear

// Args: project_root input_file output(result)_file_path target_varlist treated_date_var w1 w2
args project_root logfile input_file output_file_path target_varlist treated_date_var w1 w2 lto target_weekday

if "`project_root'" != "" {
    cd "`project_root'"
	adopath + "`project_root'/stata/ado" // Register ADO folder
}

capture log close
log using "`logfile'",replace

capture mkdir "`output_file_path'"

use "`input_file'", clear


if "`target_varlist'" == "all" {
    ds, has(type numeric)
    local n_varlist `r(varlist)'
	unab drop_varlist : *date* *day* tokenized_* nontokenized_d* tic_num treated_post cohort rele_week
	local target_varlist : list n_varlist - drop_varlist
	dis "`target_varlist'"
}

if "`lto'" == "True" {
	drop if treated_day==.
}

keep if rele_week >=-`w1' & rele_week<=`w2'
sum rele_week
gen week_num = rele_week - r(min) + 1
local xline = `w1' +0.5

foreach i of varlist `target_varlist'{
	dis _n _n
	dis "============================================="
	dis "Current variable: `i'"
	capture reghdfe `i' tokenized_d*, absorb(tic_num#cohort week_num#cohort) vce(cluster tic_num) nocons
	if _rc {
		dis "ERROR occurs when regressing on `i' (1line)"
	}
	else{
		coefplot, keep(tokenized_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("`i'")
		graph export "`output_file_path'/`treated_date_var'-`target_weekday'-`i'_`w1'_`w2'-1.pdf", replace
	}
	
	capture coefplot_2lines, ///
        y_var(`i') w1(`w1') w2(`w2') ///
        title("`i'") plotname("`i'") ///
		fe("tic_num#cohort") cluster("tic_num") nolegend
	if _rc {
		dis "ERROR occurs when regressing on `i' (2lines)"
	}
	else{
		graph export "`output_file_path'/`treated_date_var'-`target_weekday'-`i'_`w1'_`w2'-2.pdf", replace
	}
	
	reghdfe `i' treated_post, absorb(tic_num#cohort week_num#cohort) vce(cluster tic_num date) nocons
	esttab using "`output_file_path'/`treated_date_var'-`target_weekday'-`i'_`w1'_`w2'.tex", replace
}
log close
