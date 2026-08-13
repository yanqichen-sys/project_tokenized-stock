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
flags.DEFINE_string('output_excel', 'results/close_amounts_ab_ba_txs.xlsx', 'Output excel file for matching records')

def has_reciprocal_transfer(group):
    """
    检查一个 Transaction Hash 内是否包含 A->B 且 B->A 的双向交易。
    （排除 A->A 自身的转账干扰）
    """
    # 提取所有有效的发送和接收对 (from, to)
    valid_txs = group[group['from_address'] != group['to_address']]
    
    if valid_txs.empty:
        return False
        
    edges = set(zip(valid_txs['from_address'], valid_txs['to_address']))
    rev_edges = set(zip(valid_txs['to_address'], valid_txs['from_address']))
    
    # 集合求交：如果存在交集，说明存在 A->B 和 B->A
    reciprocal = edges.intersection(rev_edges)
    
    return len(reciprocal) > 0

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
    
    logger.info("Step 1: Applying volume variance filters...")
    
    # 第一步：按 transaction_hash 聚合，筛选出满足基础条件（数量、金额差异）的 Hash
    agg_df = df_transfers.groupby('transaction_hash').agg(
        tx_count=('amount_numeric', 'count'),
        unique_amounts=('amount_numeric', 'nunique'),
        min_abs=('abs_amount', 'min'),
        max_abs=('abs_amount', 'max')
    )
    
    # 过滤逻辑 1-3：
    # 1. tx_count > 1: 必须有多笔 transfer
    # 2. unique_amounts > 1: amount 不能完全一样
    # 3. 误差 <= 3%
    mask = (
        (agg_df['tx_count'] > 1) &
        (agg_df['unique_amounts'] > 1) &
        (agg_df['min_abs'] > 0) &
        ((agg_df['max_abs'] - agg_df['min_abs']) / agg_df['min_abs'] <= 0.03)
    )
    
    candidate_hashes = agg_df[mask].index
    logger.info(f"Found {len(candidate_hashes)} hashes passing volume variance criteria.")
    
    # 第二步：在这些候选 Hash 中，强制要求必须存在 A->B 且 B->A 的拓扑结构
    logger.info("Step 2: Checking for A->B, B->A reciprocal structures...")
    
    candidate_df = df_transfers[df_transfers['transaction_hash'].isin(candidate_hashes)]
    
    # 利用自定义过滤函数，筛选出满足条件的最终 Hash 列表
    if not candidate_df.empty:
        valid_hashes = candidate_df.groupby('transaction_hash').filter(has_reciprocal_transfer)['transaction_hash'].unique()
    else:
        valid_hashes = []
        
    logger.info(f"Final target located: {len(valid_hashes)} transaction hashes match ALL criteria.")
    
    # 提取并格式化输出数据
    result_df = df_transfers[df_transfers['transaction_hash'].isin(valid_hashes)].copy()
    result_df = result_df.drop(columns=['amount_numeric', 'abs_amount'])
    
    if 'time' in result_df.columns:
        result_df = result_df.sort_values(by=['transaction_hash', 'time'])
    else:
        result_df = result_df.sort_values(by=['transaction_hash'])
        
    logger.info(f"Exporting {len(result_df)} records to {output_excel}...")
    result_df.to_excel(output_excel, index=False)
    
    logger.info(f"Done! Time elapsed: {(time.time() - start_time):.2f} sec")

if __name__ == "__main__":
    app.run(main)