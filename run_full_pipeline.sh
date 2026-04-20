#!/bin/bash

set -e
source venv/Scripts/activate

stata() {
    "/c/Program Files/StataNow19/StataMP-64.exe" "$@"
}

echo "--------------------------Collect Data--------------------------"
## Fetch via api from https://dune.com/growthepie/robinhood-stock
# contains: (robinhood) contract_address - tic - block_time_utc
python "src/dune_query.py" \
    --query_id "5429585" \
    --output "data/raw/robinhood-address_tic_blocktime.csv"


## Fetch via api from https://dune.com/the_flyingfish_glide/xstocks
# contains: (xstock) contract_address - tic - first_mint_utc
python "src/dune_query.py" \
    --query_id "5375396" \
    --output "data/raw/xstock_mint_date.csv"

## Fetch via api from https://dune.com/nifty0x_team/ondo-tokenized-stocks-and-etfs
# contains: (ondo) contract_address - tic
python "src/dune_query.py" \
    --query_id "6495414" \
    --output "data/raw/ondo_tic_address.csv"




eco "--------------------------Clean Data--------------------------"

# check trading days; generate day index for each trading day
# convert: block_time_utc -> block_time_et -> block_date
# merge taq and ((robinhood) contract_address - tic - block_time_utc), on "tic"
python "src/TAQ_tradingday_merge.py" \
    --input_taq "data/raw/TAQ20240101_20251231.csv" \
    --input_robinhood "data/raw/robinhood-address_tic_blocktime.csv" \
    --output_parquet "data/cleaned/taq_rbh_bd.parquet" \
    --output_csv "data/cleaned/taq_rbh_bd.csv"


# convert deployment_time_utc -> deploy_time_et -> deploy_date
# merge "data/cleaned/taq_rbh_bd.csv" and (robinhood) deployment time, on "tic"
python "src/robinhood_deploy_merge.py" \
    --input_parquet "data/cleaned/taq_rbh_bd.parquet" \
    --input_rbh_deployment "data/raw/contract_deployments_20251229_032525.csv" \
    --output_parquet "data/cleaned/taq_rbh.parquet" \
    --output_csv "data/cleaned/taq_rbh.csv"


python "src/ondo_deploy_merge.py" \
    --input_parquet "data/cleaned/taq_rbh.parquet" \
    --input_ondo_deployment "data/raw/ondo_v2_20251214_174749 (Complete).csv" \
    --ondo_tic_address "data/raw/ondo_tic_address.csv" \
    --output_parquet "data/cleaned/taq_rbh_ondo.parquet" \
    --output_csv "data/cleaned/taq_rbh_ondo.csv"


python "src/xstock_mint_merge.py" \
    --input_parquet "data/cleaned/taq_rbh_ondo.parquet" \
    --input_xst_mint "data/raw/xstock_mint_date.csv" \
    --output_parquet "data/cleaned/taq_rbh_ondo_xst.parquet" \
    --output_csv "data/cleaned/taq_rbh_ondo_xst.csv"



echo "--------------------------Stack--------------------------"
## import csv 
# convert .csv to .dta format for faster loading
# Args: 1=root_path 2=input_csv 3=output_dta 
stata //e do "stata/csv_importer.do" \
    "." \
    "csv_importer-taq_rbh_ondo_xst.log" \
    "data/cleaned/taq_rbh_ondo_xst.csv" \
    "data/cleaned/taq_rbh_ondo_xst.dta"

## Stack sample centering around block date
# event window = [-w1, w2]
# Args: root_path input_dta output_dta target_varlist  treatment_date_var window_start window_end
echo "robinhod:"
stata //e do "stata/stacking_prep.do" \
    "." \
    "stacking_prep-deploy_date_rbh.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_rbh_15_15.dta" \
    "all" \
    "deploy_date_rbh" \
    15 15

echo "ondo:"
stata //e "stata/stacking_prep.do" \
    "." \
    "stacking_prep-deploy_date_ondo.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_ondo_15_15.dta" \
    "all" \
    "deploy_date_ondo" \
    15 15

echo "xstocks:"
stata //e "stata/stacking_prep.do" \
    "." \
    "stacking_prep-mint_date_xst.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_mint_xst_15_15.dta" \
    "all" \
    "mint_date_xst" \
    15 15

echo "first:"
stata //e "stata/stacking_prep.do" \
    "." \
    "stacking_prep-first_date.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_first_15_15.dta" \
    "all" \
    "first_date" \
    15 15




echo "--------------------------Analyze--------------------------"
## Perform stacked DID analysis:
# Args: project_root input_file output(results)_file_path target_varlist treated_date_var w1 w2
echo "robinhod:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "DID_deploy_rbh.log" \
    "data/cleaned/stacked_deploy_rbh_15_15.dta" \
    "results/stacked_deploy_rbh_15_15" \
    "all" \
    "deploy_date_rbh" \
    15 15 \
    "False"

echo "robinhod-lto:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "data/cleaned/stacked_deploy_rbh_15_15.dta" \
    "results/stacked_deploy_rbh_15_15-lto" \
    "all" \
    "deploy_date_rbh" \
    15 15 \
    "True"

echo "first:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "DID_first.log" \
    "data/cleaned/stacked_first_15_15.dta" \
    "results/stacked_first_15_15" \
    "all" \
    "first_date" \
    15 15 \
    "False"


echo "first-lto:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "DID_first.log" \
    "data/cleaned/stacked_first_15_15.dta" \
    "results/stacked_first_15_15-lto" \
    "all" \
    "first_date" \
    15 15 \
    "True"


echo "xstocks:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "DID_mint_date_xst.log" \
    "data/cleaned/stacked_mint_xst_15_15.dta" \
    "results/stacked_mint_xst_15_15" \
    "all" \
    "mint_date_xst" \
    15 15 \
    "False"

echo "ondo:"
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "DID_deploy_date_ondo.log" \
    "data/cleaned/stacked_deploy_ondo_15_15.dta" \
    "results/stacked_deploy_ondo_15_15" \
    "all" \
    "deploy_date_ondo" \
    15 15


stata //e "stata/regress_by_cohort.do" "." "data/cleaned/stacked_deploy_rbh_15_15.dta" "results/test" "deploy_date_rbh" 15 15 hindex



echo "--------------------------before_holiday--------------------------"

echo "xstock:"
stata //e "stata/before_holiday_2425.do" \
    "." \
    "before_holiday_mint_xst.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_mint_xst" \
    "tr_seqnum_close n_*_trade total_vol buy_dv_* sell_dv_* total_dv_* total_*_m total_trade* total_vol_wrds" \
    "mint_date_xst" \
    5 5 \
    "2024-07-04 2024-09-02 2024-11-28 2024-12-25" \
    "2025-07-04 2025-09-01 2025-11-27 2025-12-25" \
    "IndependenceDay LaborDay Thanksgiving Christmas"

echo "ondo:"
stata //e "stata/before_holiday_2425.do" \
    "." \
    "before_holiday_deploy_ondo.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_deploy_ondo" \
    "tr_seqnum_close n_*_trade total_vol buy_dv_* sell_dv_* total_dv_* total_*_m total_trade* total_vol_wrds" \
    "deploy_date_ondo" \
    5 5 \
    "2024-09-02 2024-11-28 2024-12-25" \
    "2025-09-01 2025-11-27 2025-12-25" \
    "LaborDay Thanksgiving Christmas"


echo "robinhood:"
stata //e "stata/before_holiday_2425.do" \
    "." \
    "before_holiday_deploy_rbh.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_deploy_rbh" \
    "tr_seqnum_close n_*_trade total_vol buy_dv_* sell_dv_* total_dv_* total_*_m total_trade* total_vol_wrds" \
    "deploy_date_rbh" \
    5 5 \
    "2024-09-02 2024-11-28 2024-12-25" \
    "2025-09-01 2025-11-27 2025-12-25" \
    "LaborDay Thanksgiving Christmas"



echo "--------------------------before_holiday + sdid--------------------------"
echo "robinhood:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_deploy_rbh.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_deploy_rbh" \
    "tr_seqnum_close" \
    "deploy_date_rbh" \
    15 3 \
    "2024-09-02 2024-11-28 2024-12-25" \
    "2025-09-01 2025-11-27 2025-12-25" \
    "LaborDay Thanksgiving Christmas"

echo "xstock:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_mint_xst.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_mint_xst" \
    "tr_seqnum_close" \
    "mint_date_xst" \
    15 3 \
    "2024-09-02 2024-11-28 2024-12-25" \
    "2025-09-01 2025-11-27 2025-12-25" \
    "LaborDay Thanksgiving Christmas"

echo "ondo:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_deploy_ondo.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_deploy_ondo" \
    "tr_seqnum_close" \
    "deploy_date_ondo" \
    15 3 \
    "2024-09-02 2024-11-28 2024-12-25" \
    "2025-09-01 2025-11-27 2025-12-25" \
    "LaborDay Thanksgiving Christmas"



echo "----------------"
echo "before holiday + sdid (the  pretreatment period is within a week)"

echo "ondo:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_deploy_ondo-2.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_4_3_ondo-2" \
    "quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw total_dollar_m" \
    "deploy_date_ondo" \
    4 3 \
    "2024-09-02" \
    "2025-09-01" \
    "LaborDay"

echo "xstock:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_deploy_xstock_4_3-2.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_4_3_xstock-2" \
    "quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw total_dollar_m" \
    "mint_date_xst" \
    4 3 \
    "2024-09-02" \
    "2025-09-01" \
    "LaborDay"

echo "robinhood:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_deploy_rbh_4_3-2.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_4_3_robinhood-2" \
    "quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw total_dollar_m" \
    "deploy_date_rbh" \
    4 3 \
    "2024-09-02" \
    "2025-09-01" \
    "LaborDay"



echo "--------------------------stacking_prep for weekday analysis--------------------------"
echo "ondo:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_ondo-Fri.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_ondo_5_5-Fri.dta" \
    "all" \
    "deploy_date_ondo" \
    5 5 \
    "Fri"

echo "xstock:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_xstock-Fri.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_mint_xst_5_5-Fri.dta" \
    "all" \
    "mint_date_xst" \
    5 5 \
    "Fri"

echo "robinhood:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_rbh-Fri.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_rbh_5_5-Fri.dta" \
    "all" \
    "deploy_date_rbh" \
    5 5 \
    "Fri"



echo "--------------------------stacked DID for weekday ananlysis--------------------------"
echo "ondo:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_deploy_date_ondo-Fri.log" \
    "data/cleaned/stacked_deploy_ondo_5_5-Fri.dta" \
    "results/stacked_deploy_ondo_5_5-Fri" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "deploy_date_ondo" \
    5 5 \
    "Fri"

echo "robinhood:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_deploy_date_rbh-Fri.log" \
    "data/cleaned/stacked_deploy_rbh_5_5-Fri.dta" \
    "results/stacked_deploy_rbh_5_5-Fri" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "deploy_date_rbh" \
    5 5 \
    "Fri"

echo "xstock:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_mint_date_xst_-Fri.log" \
    "data/cleaned/stacked_mint_xst_5_5-Fri.dta" \
    "results/stacked_mint_xst_5_5-Fri" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "mint_date_xst" \
    5 5 \
    "Fri"



echo "stacking_prep for weekday analysis:"
echo "ondo:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_ondo-Mon.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_ondo_5_5-Mon.dta" \
    "all" \
    "deploy_date_ondo" \
    5 5 \
    "Mon"

echo "xstock:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_xstock-Mon.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_mint_xst_5_5-Mon.dta" \
    "all" \
    "mint_date_xst" \
    5 5 \
    "Mon"

echo "robinhood:"
stata //e "stata/stacking_prep_weekday.do" \
    "." \
    "stacking_prep-deploy_date_rbh-Mon.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "data/cleaned/stacked_deploy_rbh_5_5-Mon.dta" \
    "all" \
    "deploy_date_rbh" \
    5 5 \
    "Mon"



echo "stacked DID for weekday ananlysis"
echo "ondo:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_deploy_date_ondo-Mon.log" \
    "data/cleaned/stacked_deploy_ondo_5_5-Mon.dta" \
    "results/stacked_deploy_ondo_5_5-Mon" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "deploy_date_ondo" \
    5 5 \
    "Mon"

echo "robinhood:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_deploy_date_rbh-Mon.log" \
    "data/cleaned/stacked_deploy_rbh_5_5-Mon.dta" \
    "results/stacked_deploy_rbh_5_5-Mon" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "deploy_date_rbh" \
    5 5 \
    "Mon"

echo "xstock:"
stata //e do "stata/stacked_DID_analysis_weekday.do" \
    "." \
    "DID_mint_date_xst_-Mon.log" \
    "data/cleaned/stacked_mint_xst_5_5-Mon.dta" \
    "results/stacked_mint_xst_5_5-Mon" \
    "tr_seqnum_close effectivespread_dollar_dw dollarrealizedspread_lr_dw quotedspread_dollar_tw bestofrdepth_dollar_tw bestbiddepth_dollar_tw total_n_trades_m total_vol_m quotedspread_percent_tw bestbiddepth_share_tw bestofrdepth_share_tw dollarpriceimpact_lr_sw percentpriceimpact_lr_sw percentrealizedspread_lr_sw" \
    "mint_date_xst" \
    5 5 \
    "Mon"
