clear

// Args: 1=root_path 2=input 3=output_file_path 
//       4=window_start 5=window_end 6=treatment_date_var
args project_root input_file output_file_path treated_date_var w1 w2

if "`project_root'" != "" {
    cd "`project_root'"
}


use "`input_file'", clear
local liqu_vars "amihud amihud_w effectivespread effectivespread_w realizedspread realizedspread_w quotedspread quotedspread_w priceimpact priceimpact_w"
local xline = `w1' +0.5

foreach i in `liqu_vars'{
	reghdfe `i' tokenized_d*, absorb(tic_num#cohort day#cohort) vce(cluster tic_num) nocons
	coefplot, keep(tokenized_d*) omit levels(95) xline(`xline') yline(0) vert recast(connected) ciopts(recast(rcap)) title("`i'")
	graph export "`output_file_path'/`treated_date_var'-`i'_`w1'_`w2'.pdf", replace
}


foreach i in `liqu_vars'{
	reghdfe `i' treated_post, absorb(tic_num#cohort day#cohort) vce(cluster tic_num date) nocons
	est store `i'
	esttab `i' using "`output_file_path'/`treated_date_var'-`i'_`w1'_`w2'.tex", replace
}