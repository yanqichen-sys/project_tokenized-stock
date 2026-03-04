*! version 1.2 Dual Line Plotter (Robust)
program define coefplot_2lines
    version 14.0
    
    // Syntax: [if] condition allows filtering (e.g., if cohort==1)
    // Options: fe() and cluster() allow usage in different regression contexts

    // title: title of the plot
    // plotname: name("`plotname'", replace)
    syntax [if], y_var(varname) w1(int) w2(int) ///
                 title(string) plotname(string) ///
                 [fe(string) cluster(string) noLEGEND]

    // Set defaults if options are missing
    if "`fe'" == ""      local fe "tic_num#cohort"
    if "`cluster'" == "" local cluster "tic_num"
    if "`legend'" != "" {
        local leg_cmd "legend(off)"
    }
    else {
        local leg_cmd "legend(order(3 "Tokenized" 4 "Non-tokenized") pos(6) rows(1))"
    }
    // handle 'if' condition
    quietly marksample touse 

    // 1. Run Regression
    // Assumption: Independent vars are named tokenized_d* (group 1) and nontokenized_d* (group 2)
    reghdfe `y_var' tokenized_d* nontokenized_d* if `touse', ///
        absorb(`fe') nocons vce(cluster `cluster')

    // 2. Extract Matrices
    matrix b = e(b)
    matrix s2 = vecdiag(e(V))

    // 3. Data Processing (Preserve original data)
    preserve
        clear
        local len = `w1' + `w2' + 1
        quietly set obs `len'

        // Init vars
        quietly gen x = .
        foreach v in y1 lower1 upper1 y0 lower0 upper0 {
            quietly gen `v' = .
        }
        
        // 4. Fill Plotting Data
        forvalues k = 1/`len' {
            quietly replace x = -`w1' + `k' - 1 in `k'

            // Group 1: Tokenized (First half of matrix)
            local c1 = b[1, `k']
            local se1 = sqrt(s2[1, `k'])
            quietly replace y1 = `c1' in `k'
            quietly replace lower1 = `c1' - 1.96 * `se1' in `k'
            quietly replace upper1 = `c1' + 1.96 * `se1' in `k'

            // Group 2: Non-Tokenized (Second half of matrix)
            local idx0 = `len' + `k'
            local c0 = b[1, `idx0']
            local se0 = sqrt(s2[1, `idx0'])
            quietly replace y0 = `c0' in `k'
            quietly replace lower0 = `c0' - 1.96 * `se0' in `k'
            quietly replace upper0 = `c0' + 1.96 * `se0' in `k'
        }

        // 5. Generate Graph (nodraw for speed)
        twoway (rarea upper1 lower1 x, color(blue%10)) ///
               (rarea upper0 lower0 x, color(red%30)) ///
               (line y1 x, color(blue%80) mcolor(ltblue) msymbol(O) msize(medium) xline(-0.5) yline(0)) ///
               (line y0 x, color(red) mcolor(red) msymbol(O) msize(medium)), ///
               xtitle("Event Day") ytitle("`y_var'") ///
               xlabel(-`w1' (1) `w2', labsize(tiny)) ///
               title("`title'") name("`plotname'", replace) ///
               `leg_cmd'
    restore
end
