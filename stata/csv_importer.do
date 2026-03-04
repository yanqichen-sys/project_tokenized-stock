clear

// Args: 1=root_path 2=input_csv 3=output_dta 
args root_path input_csv output_dta

if "`project_root'" != "" {
    cd "`project_root'"
}

import delimited "`input_csv'", clear
save "`output_dta'",replace