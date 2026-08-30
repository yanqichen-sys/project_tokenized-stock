#!/bin/bash
stata() {
    "/c/Program Files/StataNow19/StataMP-64.exe" "$@"
}

source "/d/tokenized stock/.venv/Scripts/activate"

python "src/tx_stats.py" \
    --input_excel="data/raw/processed_tx/AAPLx_processed.xlsx" \
    --output_excel="custom_stats_summary.xlsx" \
    --top_n_count=10 \
    --top_n_volume=10 \
    --output_dir="results/tx_stats"

python "src/tx_merged_stats.py" \
    --input_excel="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_merged_stats/stats_summary.xlsx" \
    --output_cleaned_csv="results/tx_merged_stats/merged_transactions.csv" \
    --top_n_count=10 \
    --top_n_volume=10 \
    --output_dir="results/tx_merged_stats"

python "src/is_intermediary.py" \
    --input_file="results/tx_merged_stats/merged_transactions.csv" \
    --output_combined_csv="results/tx_merged_stats/intermediary_ratios.csv"


python "src/close_amounts_tx.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_stats/close_amounts_txs.xlsx"


python "src/close_amounts_routing.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_stats/close_amounts_routing_txs.xlsx"

python "src/close_amounts_twoway.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_stats/close_amounts_twoway.xlsx"


python "src/token_liquidity.py" \
    --input_file="results/tx_merged_stats/merged_transactions.csv" \
    --output_excel="data/cleaned/daily_liquidity/APPL.xlsx"


# 1. 运行 tx_merged_stats.py
# 它会读取 data/raw/processed_tx/ 下所有的csv，并输出到 results/tx_merged_stats/
# 对于每个 xxx.csv，都会生成 xxx_merged.csv, xxx_stats_summary.xlsx 以及对应的图片
python "src/tx_net.py" \
    --input_folder="data/raw/processed_tx" \
    --output_folder="data/cleaned/net_tx"

# 2. 运行 is_intermediary.py
# 它会读取 results/tx_merged_stats/ 下所有的csv (比如上一步生成的 xxx_merged.csv)
# 对于每个 csv，输出为相应前缀 + "_passthrough_ratio.csv"
python "src/is_intermediary.py" \
    --input_folder="data/cleaned/net_tx" \
    --output_folder="data/cleaned/net_tx/intermediary_ratio"

# 3. 运行 token_liquidity.py (Batch Processing)
# 读取 tx_net (步骤1) 的输出 和 intermediary_ratio (步骤2) 的输出
# 结合生成多维度的 daily liquidity 面板数据，并输出为 CSV
python "src/token_liquidity.py" \
    --input_folder="data/cleaned/net_tx" \
    --ratio_folder="data/cleaned/net_tx/intermediary_ratio" \
    --output_folder="data/cleaned/daily_liquidity"


# 4. 运行 analyze_liquidity.py
# 读取 daily_liquidity 文件夹下的所有 CSV，输出统计分析结果和图表
python "src/analyze_liquidity.py" \
    --input_folder="data/cleaned/daily_liquidity" \
    --output_excel="results/exclusion_impact/impact_sumarry.xlsx" \
    --output_plot="results/exclusion_impact/trading_days_distribution.png"


# 5. 运行 trading_frequency.py
# 计算每个 token 在其生命周期内的交易日频率（工作日与自然日分别计算）
python "src/trading_frequency.py" \
    --input_folder="data/raw/processed_tx" \
    --output_excel="results/trading_frequency/summary.xlsx" \
    --output_plot_workdays="results/trading_frequency/trading_freq_workdays.png" \
    --output_plot_calendardays="results/trading_frequency/trading_freq_calendardays.png"

python src/firstdates_xst.py \
    --sol_folder="data/raw/processed_tx" \
    --eth_mint_csv='data/raw/Etherscan_dl/results/Backed_Deployer_deploytoken1_contract_deployments_20260319_161219.csv' \
    --eth_tx_csv='data/raw/Etherscan_dl/results/Backed_Deployer_deploytoken1_contract_transactions_20260319_084305.csv' \
    --output_excel="data/cleaned/firstdates_xst.xlsx" \
    --output_plot_mint="results/firstdates/first_mint_xst.png" \
    --output_plot_transfer="results/firstdates/first_transfer_xst.png"



python src/firstdates_xst_ondo.py \
    --ondo_csv "data/raw/Etherscan_dl/results/Ondo_Finance_contract_transactions_20260319_083422.csv" \
    --prev_xlsx "data/cleaned/firstdates_xst.xlsx" \
    --out_xlsx "data/cleaned/firstdates_xst_ondo.xlsx" \
    --out_dir "results/firstdates_xst_ondo"


python src/merge_firstdates_impact.py \
    --dates_file "data/cleaned/firstdates_xst_ondo.xlsx"\
    --impact_file "results/exclusion_impact/exclusion_impact.xlsx" \
    --out_file "data/cleaned/daysgap_xst_ondo.xlsx"

python src/merge_daysgap_liquidity.py \
    --input_daysgap "data/cleaned/daysgap_xst_ondo.xlsx" \
    --input_liquidity "data/cleaned/daily_liquidity" \
    --output_file "data/cleaned/daily_liquidity_daysgap.csv"




//=========================================================
// Calling Code Example
//=========================================================
* Arguments description (in order):
* arg 1: project_root       - Path to the project root directory (e.g., ".")
* arg 2: logfile            - Path for the log file
* arg 3: input_file         - Path to the input raw/cleaned CSV data
* arg 4: output_dta         - Path to save the stacked DID DTA data
* arg 5: output_pdf_folder  - Directory path to save regression plots (PDFs)
* arg 6: liquidity_varlist  - List of dependent variables for regression (space-separated)
* arg 7: w1                 - Length of pre-event window
* arg 8: w2                 - Length of post-event window
* arg 9: winsor_cutoff      - Percentile for winsorization (e.g., 99; pass "False" to disable)
* arg 10: treatment_date_var- Variable name for the treatment group event date
* arg 11: control_date_var  - Variable name for the control group event date (to compute transfer_gap)
* arg 12: gap_filter_cond   - Custom condition to filter transfer_gap. 
*                             Examples: 
*                               "[30, +inf)"              -> "transfer_gap >= 30"
*                               "(-inf, -30] U [30, +inf)"-> "abs(transfer_gap) >= 30"  (or "transfer_gap >= 30 | transfer_gap <= -30")
*                               "(-inf, -30]"             -> "transfer_gap <= -30"
*                             Pass "" if no additional gap filter is needed.
* arg 13: panel_id          - Variable name for panel data ID (individual level)
* arg 14: time_id           - Variable name for panel data time (time level)


stata //e "stata/stacked_did_token.do" \
    "D:/tokenized stock" \
    "results/stackedDID_xst_ondo_lto_30.log" \
    "data/cleaned/daily_liquidity_daysgap.csv" \
    "data/cleaned/stacking_xst_ondo_30_30.dta" \
    "results/stackedDID_xst_ondo_lto_30" \
    "token_volume roll_measure turnover amihud_illiquidity" \
    30 30 \
    99 \
    "first_transfer_ondo" \
    "first_transfer_sol" \
    "abs(transfer_gap) >= 30 & transfer_gap!=." \
    "token_name" \
    "date"

stata //e "stata/stacked_did_token.do" \
    "D:/tokenized stock" \
    "results/stackedDID_xst_ondo_allcon_30.log" \
    "data/cleaned/daily_liquidity_daysgap.csv" \
    "data/cleaned/stacking_xst_ondo_30_30.dta" \
    "results/stackedDID_xst_ondo_allcon_30" \
    "token_volume roll_measure turnover amihud_illiquidity" \
    30 30 \
    99 \
    "first_transfer_ondo" \
    "first_transfer_sol" \
    "abs(transfer_gap) >= 30" \
    "token_name" \
    "date"



stata //e "stata/stacked_did_token.do" \
    "D:/tokenized stock" \
    "results/stackedDID_xst_ondo_lto_60.log" \
    "data/cleaned/daily_liquidity_daysgap.csv" \
    "data/cleaned/stacking_xst_ondo_30_30.dta" \
    "results/stackedDID_xst_ondo_lto_60" \
    "token_volume roll_measure turnover amihud_illiquidity" \
    30 30 \
    99 \
    "first_transfer_ondo" \
    "first_transfer_sol" \
    "abs(transfer_gap) >= 60 & transfer_gap!=." \
    "token_name" \
    "date"


stata //e "stata/stacked_did_token.do" \
    "D:/tokenized stock" \
    "results/stackedDID_xst_ondo_allcon_60.log" \
    "data/cleaned/daily_liquidity_daysgap.csv" \
    "data/cleaned/stacking_xst_ondo_30_30.dta" \
    "results/stackedDID_xst_ondo_allcon_60" \
    "token_volume roll_measure turnover amihud_illiquidity" \
    30 30 \
    99 \
    "first_transfer_ondo" \
    "first_transfer_sol" \
    "abs(transfer_gap) >= 60" \
    "token_name" \
    "date"
