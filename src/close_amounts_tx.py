from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import time
import logging

def setup_logging(name):
    logger = logging.getLogger(name)
    if not logger.handlers:
        logger.setLevel(logging.INFO)
        handler = logging.StreamHandler()
        formatter = logging.Formatter('%(asctime)s - %(levelname)s - %(message)s')
        handler.setFormatter(formatter)
        logger.addHandler(handler)
    return logger

logger = setup_logging(Path(__file__).stem)

FLAGS = flags.FLAGS
flags.DEFINE_string('input_file', 'data/raw/processed_tx/AAPLx_processed.csv', 'Path to raw csv file')
flags.DEFINE_string('output_excel', 'results/close_amounts_txs.xlsx', 'Output excel file for matching records')

def main(argv):
    start_time = time.time()
    
    input_file = Path(FLAGS.input_file)
    output_excel = Path(FLAGS.output_excel)
    output_excel.parent.mkdir(parents=True, exist_ok=True)
    
    logger.info(f"Loading data from {input_file}...")
    df = pd.read_csv(input_file)
    
    if 'Unnamed: 0' in df.columns:
        df = df.drop(columns=['Unnamed: 0'])
        
    # 仅过滤出 transfer 记录
    df_transfers = df[df['method'] == 'transfer'].copy()
    
    # 确保 amount 是数值类型，并计算绝对值
    df_transfers['amount_numeric'] = pd.to_numeric(df_transfers['amount'], errors='coerce')
    df_transfers = df_transfers.dropna(subset=['amount_numeric'])
    df_transfers['abs_amount'] = df_transfers['amount_numeric'].abs()
    
    logger.info("Aggregating and applying 3% difference filter...")
    
    # 按 transaction_hash 进行分组聚合计算
    agg_df = df_transfers.groupby('transaction_hash').agg(
        tx_count=('amount_numeric', 'count'),
        unique_amounts=('amount_numeric', 'nunique'),
        min_abs=('abs_amount', 'min'),
        max_abs=('abs_amount', 'max')
    )
    
    # 核心过滤逻辑：
    # 1. tx_count > 1: 必须有多笔 transfer 记录
    # 2. unique_amounts > 1: amount 不能完全一样（至少有两个不同的 amount）
    # 3. min_abs > 0: 防止除以 0 的情况
    # 4. 误差 <= 3%: (最大值 - 最小值) / 最小值 <= 0.03
    mask = (
        (agg_df['tx_count'] > 1) &
        (agg_df['unique_amounts'] > 1) &
        (agg_df['min_abs'] > 0) &
        ((agg_df['max_abs'] - agg_df['min_abs']) / agg_df['min_abs'] <= 0.03)
    )
    
    valid_hashes = agg_df[mask].index
    
    logger.info(f"Found {len(valid_hashes)} transaction hashes matching the criteria.")
    
    # 从原始 df 中提取所有符合条件的完整记录
    # （不仅保留 transfer，同一 hash 下的其它 method 如果您也想看，可以改为 df[df['transaction_hash'].isin(...)]）
    # 这里我们按要求输出符合条件的 transfer 记录
    result_df = df_transfers[df_transfers['transaction_hash'].isin(valid_hashes)].copy()
    
    # 清理掉辅助计算的列，保持输出的干净
    result_df = result_df.drop(columns=['amount_numeric', 'abs_amount'])
    
    # 按照 transaction_hash 和 time 排序，方便在 Excel 中逐笔审查
    if 'time' in result_df.columns:
        result_df = result_df.sort_values(by=['transaction_hash', 'time'])
    else:
        result_df = result_df.sort_values(by=['transaction_hash'])
        
    logger.info(f"Exporting {len(result_df)} records to {output_excel}...")
    result_df.to_excel(output_excel, index=False)
    
    logger.info(f"Done! Time elapsed: {(time.time() - start_time):.2f} sec")

if __name__ == "__main__":
    app.run(main)