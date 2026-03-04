#!/bin/bash

set -e
source venv/Scripts/activate

### Collect Data:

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


### Clean Data:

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



### Analyze:

## import csv 
# convert .csv to .dta format for faster loading
# Args: 1=root_path 2=input_csv 3=output_dta 
stata //e do "stata/csv_importer.do" \
    "." \
    "data/cleaned/taq_rbh_ondo_xst.csv" \
    "data/cleaned/taq_rbh_ondo_xst.dta"

## Stack sample centering around deployment date
# `1'= project_root (".") `2' = input, `3'= output (sample stacked), `4'= centered treatment, `5'=w1, `6'=w2
# event window = [-w1, w2]
stata //e do "stata/stacking_prep.do" \
    "." \
    "data/cleaned/taq_rbh_bd_dd.dta" \
    "data/cleaned/stacked_rbh_deployment_15_15.dta" \
    "deploy_date" \
    15 15

## Perform stacked DID around deployment date:
# `1'= project_root (".") `2' = input, `3'= output file path, `4'= centered treatment, `5'=w1, `6'=w2
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "data/cleaned/stacked_rbh_deployment_15_15.dta" \
    "results/stacked_robinhood" \
    "deploy_date" \
    15 15


## Regress by cohort (to check the results of stacked DID)
# `1'= project_root (".") `2' = input, `3'= output file path, `4'= centered treatment, `5'=w1, `6'=w2
stata //e do "stata/regress_by_cohort.do" \
    "." \
    "data/cleaned/stacked_rbh_deployment_15_15.dta" \
    "results/stacked_robinhood" \
    "deploy_date" \
    15 15 \
    "quotedspread_w"




## Stack sample centering around block date
# event window = [-w1, w2]
# `1'= project_root `2' = input, `3'= output (sample stacked), `4'= centered treatment, `5'=w1, `6'=w2
stata //e do "stata/stacking_prep.do" \
    "." \
    "data/cleaned/taq_rbh_bd_dd.dta" \
    "data/cleaned/stacked_rbh_block_15_15.dta" \
    "block_date" \
    15 15


## Perform stacked DID around block date:
# `1'= project_root (".") `2' = input, `3'= output file path, `4'= centered treatment, `5'=w1, `6'=w2
stata //e do "stata/stacked_DID_analysis.do" \
    "." \
    "data/cleaned/stacked_rbh_block_15_15.dta" \
    "results/stacked_robinhood" \
    "block_date" \
    15 15


