clear

// Args: 1=project_root 2=input_csv 3=output_dta 
args project_root logfile input_csv output_dta


if "`project_root'" != "" {
    cd "`project_root'"
}
capture log close
log using "`logfile'",replace

import delimited "`input_csv'", clear
save "`output_dta'",replace
log close
