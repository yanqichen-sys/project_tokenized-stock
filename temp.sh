#!/bin/bash
stata() {
    "/c/Program Files/StataNow19/StataMP-64.exe" "$@"
}

source "/d/tokenized stock/.venv/Scripts/activate"


echo "xstock:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_19_3_xstock_ci_log_bs.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_19_3_xstock_ci_log_bs" \
    "log_total_dollar_m log_total_n_trades_m log_total_vol_m total_dollar_m total_n_trades_m total_vol_m" \
    "mint_date_xst" \
    9 3 \
    "2024-09-02" \
    "2025-09-01" \
    "LaborDay"


echo "xstock:"
stata //e "stata/before_holiday_sdid.do" \
    "." \
    "before_holiday_sdid_19_3_xstock_ci_log_bs.log" \
    "data/cleaned/taq_rbh_ondo_xst.dta" \
    "results/before_holiday_sdid_19_3_xstock_ci_log_bs" \
    "total_vol_m" \
    "mint_date_xst" \
    9 3 \
    "2024-09-02" \
    "2025-09-01" \
    "LaborDay"



python "src/tx_stats.py" \
    --input_excel="data/raw/processed_tx/AAPLx_processed.xlsx" \
    --output_excel="custom_stats_summary.xlsx" \
    --top_n_count=10 \
    --top_n_volume=10 \
    --output_dir="results/tx_stats"

python "src/tx_merged_stats.py" \
    --input_excel="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_merged_stats/stats_summary.xlsx" \
    --top_n_count=10 \
    --top_n_volume=10 \
    --output_dir="results/tx_merged_stats"


python "src/tx_merged_stats.py" \
    --input_excel="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_excel="results/tx_merged_stats/stats_summary.xlsx" \
    --output_cleaned_csv="results/tx_merged_stats/merged_transactions.csv" \
    --top_n_count=10 \
    --top_n_volume=10 \
    --output_dir="results/tx_merged_stats"




python "src/is_intermediary.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_vol_csv="results/tx_stats/intermediary_vol_ratios.csv" \
    --output_count_csv="results/tx_stats/intermediary_count_ratios.csv"


python "src/is_intermediary.py" \
    --input_file="results/tx_merged_stats/merged_transactions.csv" \
    --output_vol_csv="results/tx_merged_stats/intermediary_vol_ratios.csv" \
    --output_count_csv="results/tx_merged_stats/intermediary_count_ratios.csv"


python "src/is_intermediary.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_vol_csv="results/tx_stats/intermediary_vol_ratios.csv" \
    --output_count_csv="results/tx_stats/intermediary_count_ratios.csv"


python "src/is_intermediary.py" \
    --input_file="data/raw/processed_tx/AAPLx_processed.csv" \
    --output_combined_csv="results/tx_stats/intermediary_ratios.csv"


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
