from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import os
import time
import logging

def setup_logging(name):
    logger = logging.getLogger(name)
    if not logger.handlers:
        logger.setLevel(logging.INFO)
        handler = logging.StreamHandler()
        formatter = logging.Formatter('%(asctime)s - %(name)s - %(levelname)s - %(message)s')
        handler.setFormatter(formatter)
        logger.addHandler(handler)
    return logger

logger = setup_logging(Path(__file__).stem)

FLAGS = flags.FLAGS
flags.DEFINE_string('input_folder', 'data/raw/processed_tx', 'Path to input folder containing raw csv files')
flags.DEFINE_string('output_folder', 'results/tx_net', 'Output folder for net csv files')

def net_transactions_in_hash(df):
    """通用净流量合并算法，并在合并后回填原有的所有 Metadata 列，并重算 value"""
    logger.info("Applying Netting Logic to net intra-hash transactions...")
    
    # --- 提取每个 hash 的首笔交易，计算 price ---
    logger.info("Calculating implied price for each transaction hash...")
    first_txs = df.drop_duplicates(subset=['transaction_hash']).copy()
    first_txs['value'] = pd.to_numeric(first_txs['value'], errors='coerce').fillna(0)
    first_txs['volume'] = pd.to_numeric(first_txs['volume'], errors='coerce').fillna(0)
    # 计算 price = value / volume (避免除以 0)
    first_txs['hash_price'] = np.where(first_txs['volume'] > 0, first_txs['value'] / first_txs['volume'], 0)
    # 构建 hash -> price 的映射字典
    price_map = dict(zip(first_txs['transaction_hash'], first_txs['hash_price']))
    # --------------------------------------------------------

    # 强制将地址转换为字符串，防止 pandas 合并时出现 float64 vs object 类型不匹配错误
    df['from_address'] = df['from_address'].astype(str)
    df['to_address'] = df['to_address'].astype(str)
    
    from_vols = df.groupby(['transaction_hash', 'from_address'])['volume'].sum().reset_index()
    from_vols.rename(columns={'from_address': 'address', 'volume': 'sent'}, inplace=True)
    
    to_vols = df.groupby(['transaction_hash', 'to_address'])['volume'].sum().reset_index()
    to_vols.rename(columns={'to_address': 'address', 'volume': 'received'}, inplace=True)
    
    net_df = pd.merge(from_vols, to_vols, on=['transaction_hash', 'address'], how='outer').fillna(0)
    net_df['net_volume'] = net_df['received'] - net_df['sent']
    net_df['net_volume'] = net_df['net_volume'].round(8)
    
    sources = net_df[net_df['net_volume'] < 0].copy()
    sinks = net_df[net_df['net_volume'] > 0].copy()
    sources['net_volume'] = sources['net_volume'].abs() 
    
    new_txs = []
    all_hashes = net_df['transaction_hash'].unique()
    source_dict = sources.groupby('transaction_hash').apply(lambda x: x[['address', 'net_volume']].values.tolist()).to_dict()
    sink_dict = sinks.groupby('transaction_hash').apply(lambda x: x[['address', 'net_volume']].values.tolist()).to_dict()
    
    for h in all_hashes:
        h_sources = source_dict.get(h, [])
        h_sinks = sink_dict.get(h, [])
        
        # 提取该 hash 的价格
        h_price = price_map.get(h, 0.0)
        
        i, j = 0, 0
        while i < len(h_sources) and j < len(h_sinks):
            src_addr, src_val = h_sources[i]
            snk_addr, snk_val = h_sinks[j]
            transfer_val = min(src_val, snk_val)
            if transfer_val > 0:
                new_txs.append({
                    'transaction_hash': h,
                    'from_address': src_addr,
                    'to_address': snk_addr,
                    'volume': transfer_val,
                    'value': transfer_val * h_price  # 按提取的 price 重算 value
                })
            h_sources[i][1] -= transfer_val
            h_sinks[j][1] -= transfer_val
            if h_sources[i][1] < 1e-8: i += 1
            if h_sinks[j][1] < 1e-8: j += 1

    # 强制指定列名。即使 new_txs 为空，后续 pd.merge 也能依据空表的 'transaction_hash' 列正常执行
    cleaned_df = pd.DataFrame(new_txs, columns=['transaction_hash', 'from_address', 'to_address', 'volume', 'value'])
    
    # ----------------------------------------------------
    # 还原原有列：将 metadata 从原 df 中映射回 cleaned_df
    # ----------------------------------------------------
    logger.info("Restoring original columns to neted dataset...")
    meta_cols = ['transaction_hash', 'symbol', 'contract_address', 'time', 'activity_type', 'method', 'token_decimals', 'total_supply']
    meta_df = df[meta_cols].drop_duplicates(subset=['transaction_hash'])
    
    acc_from = df[['transaction_hash', 'from_address', 'from_token_account']].rename(columns={'from_address':'address', 'from_token_account':'token_account'})
    acc_to = df[['transaction_hash', 'to_address', 'to_token_account']].rename(columns={'to_address':'address', 'to_token_account':'token_account'})
    acc_map = pd.concat([acc_from, acc_to]).dropna().drop_duplicates(subset=['transaction_hash', 'address'])
    
    cleaned_df = pd.merge(cleaned_df, meta_df, on='transaction_hash', how='left')
    cleaned_df = pd.merge(cleaned_df, acc_map.rename(columns={'address':'from_address', 'token_account':'from_token_account'}), on=['transaction_hash', 'from_address'], how='left')
    cleaned_df = pd.merge(cleaned_df, acc_map.rename(columns={'address':'to_address', 'token_account':'to_token_account'}), on=['transaction_hash', 'to_address'], how='left')

    logger.info(f"--- Merge Stats ---")
    logger.info(f"Original Transactions: {len(df)}")
    logger.info(f"Merged Transactions: {len(cleaned_df)}")
    return cleaned_df

def main(argv):
    start_time = time.time()
    
    input_folder = Path(FLAGS.input_folder)
    out_dir = Path(FLAGS.output_folder)
    out_dir.mkdir(parents=True, exist_ok=True)
    
    if not input_folder.exists() or not input_folder.is_dir():
        logger.error(f"Input folder '{input_folder}' does not exist or is not a directory.")
        return

    csv_files = list(input_folder.glob('*.csv'))
    if not csv_files:
        logger.warning(f"No CSV files found in {input_folder}")
        return

    # ================= 循环处理每个文件 =================
    for input_file in csv_files:
        stem = input_file.stem
        logger.info(f"========== Processing {input_file.name} ==========")
        
        # 动态指定输出路径，仅保留 _net.csv
        output_cleaned_csv = out_dir / f"{stem}_net.csv"
        
        logger.info(f"Reading Input File: {input_file}")
        df_raw = pd.read_csv(input_file)
        if 'Unnamed: 0' in df_raw.columns:
            df_raw = df_raw.drop(columns=['Unnamed: 0'])
        
        # 拆分数据：仅对 transfer 交易应用合并算法
        df_transfers = df_raw[df_raw['method'] == 'transfer'].copy()
        df_others = df_raw[df_raw['method'] != 'transfer'].copy()
        
        # 核心：执行合并并输出带原有列的 CSV
        df_net_transfers = net_transactions_in_hash(df_transfers)
        
        # 将被剔除的 mint/burn 重新拼接回去，保留完整生态
        df_net = pd.concat([df_net_transfers, df_others], ignore_index=True)
        if 'time' in df_net.columns:
            df_net = df_net.sort_values(by=['time', 'transaction_hash'])
        
        # 输出为 CSV
        df_net.to_csv(output_cleaned_csv, index=False)
        logger.info(f"Merged transaction list saved to: {output_cleaned_csv}")

    logger.info(f"All Jobs Done. Total Time: {(time.time()-start_time)/60:.2f} min")

if __name__ == "__main__":
    app.run(main)