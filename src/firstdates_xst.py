from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import time
import logging
import matplotlib.pyplot as plt
from matplotlib.colors import ListedColormap
import matplotlib.patches as mpatches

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
flags.DEFINE_string('sol_folder', '', 'Folder containing Solana tx CSVs')
flags.DEFINE_string('eth_mint_csv', '', 'Path to ETH mint/deployments CSV')
flags.DEFINE_string('eth_tx_csv', '', 'Path to ETH transactions CSV')
flags.DEFINE_string('output_excel', '', 'Path for output excel')
flags.DEFINE_string('output_plot_mint', '', 'Path for first mint plot')
flags.DEFINE_string('output_plot_transfer', '', 'Path for first transfer plot')

def clean_token_name(val):
    """清洗 Token 名称，抹平链与链之间的命名差异 (如 BAC.x 变为 BACx)"""
    if pd.isna(val):
        return 'Unknown'
    return str(val).replace('.', '').replace(' ', '').strip()

def find_column(df, keywords):
    """智能匹配列名"""
    cols = [c.lower().strip() for c in df.columns]
    for kw in keywords:
        if kw in cols:
            return df.columns[cols.index(kw)]
    for col in df.columns:
        for kw in keywords:
            if kw in col.lower():
                return col
    return None

def process_solana_folder(folder_path):
    folder = Path(folder_path)
    csv_files = list(folder.glob('*.csv'))
    
    sol_data = []
    global_max_date = pd.to_datetime('1970-01-01')
    
    for file in csv_files:
        try:
            df = pd.read_csv(file)
        except Exception:
            continue
            
        if df.empty:
            continue
            
        # 1. 强力时间解析 (修复毫秒级时间戳导致越界 NaT 的致命错误)
        date_col = find_column(df, ['date', 'block_timestamp', 'timestamp', 'time', 'blocktime', 'created_at'])
        if not date_col:
            continue
            
        raw_dates = df[date_col]
        parsed = pd.to_datetime(raw_dates, utc=True, errors='coerce')
        valid_parsed = parsed.dropna()
        
        # 如果初步解析结果全是 1970 年，说明输入的是 Unix 时间戳
        if not valid_parsed.empty and (valid_parsed.dt.year == 1970).all():
            numeric_dates = pd.to_numeric(raw_dates, errors='coerce').dropna()
            if not numeric_dates.empty:
                # 智能判定：如果数值极大(>1e11)，必然是毫秒(ms)而非秒(s)
                if (numeric_dates > 1e11).all():
                    parsed = pd.to_datetime(numeric_dates, unit='ms', utc=True, errors='coerce')
                else:
                    parsed = pd.to_datetime(numeric_dates, unit='s', utc=True, errors='coerce')
                    
        df['parsed_date'] = parsed.dt.tz_localize(None).dt.floor('D')
        
        # 2. 提取并清洗代币名称
        token_col = find_column(df, ['symbol', 'token_name', 'token', 'name'])
        raw_name = df[token_col].iloc[0] if token_col else file.stem.split('_')[0]
        token_name = clean_token_name(raw_name)
        
        # 3. 广域搜寻 Mint 和 Transfer（同时扫描 method 和 activity_type 等）
        method_cols = [c for c in df.columns if any(kw in c.lower() for kw in ['method', 'type', 'event', 'action', 'instruction', 'tx_type', 'activity_type'])]
        mint_dates = []
        transfer_dates = []
        
        for col in method_cols:
            col_lower = df[col].astype(str).str.lower()
            mints = df[col_lower.str.contains('mint', case=False, na=False)]['parsed_date']
            transfers = df[col_lower.str.contains('transfer', case=False, na=False)]['parsed_date']
            
            if not mints.empty: mint_dates.append(mints.min())
            if not transfers.empty: transfer_dates.append(transfers.min())
                
        first_mint = min(mint_dates) if mint_dates else pd.NaT
        first_transfer = min(transfer_dates) if transfer_dates else pd.NaT
            
        current_max = df['parsed_date'].max()
        if pd.notna(current_max) and current_max > global_max_date:
            global_max_date = current_max
            
        sol_data.append({
            'token_name': token_name,
            'first_mint_sol': first_mint,
            'first_transfer_sol': first_transfer
        })
        
    sol_df = pd.DataFrame(sol_data)
    if not sol_df.empty:
        # 同一 Token 出现多次时取最早时间
        sol_df = sol_df.groupby('token_name', as_index=False).min()
        
    return sol_df, global_max_date

def process_ethereum_file(file_path, date_type):
    try:
        df = pd.read_csv(file_path)
    except Exception as e:
        return pd.DataFrame(), pd.to_datetime('1970-01-01')
        
    if df.empty:
        return pd.DataFrame(), pd.to_datetime('1970-01-01')
        
    date_col = find_column(df, ['date', 'datetime', 'timestamp', 'time'])
    token_col = find_column(df, ['tokenname', 'token', 'contractname', 'name', 'symbol'])
    addr_col = find_column(df, ['contract_address', 'contractaddress', 'address', 'tokenaddress'])
    
    if not date_col or not addr_col:
        return pd.DataFrame(), pd.to_datetime('1970-01-01')
        
    df['parsed_date'] = pd.to_datetime(df[date_col], utc=True, errors='coerce').dt.tz_localize(None).dt.floor('D')
    df['contract_address'] = df[addr_col].astype(str).str.strip()
    df[f'{date_type}_name'] = df[token_col].astype(str).str.strip() if token_col else 'Unknown'
    
    grouped = df.groupby('contract_address').agg({
        f'{date_type}_name': 'first',
        'parsed_date': 'min'
    }).reset_index()
    
    grouped.rename(columns={'parsed_date': f'first_{date_type}_eth'}, inplace=True)
    return grouped, df['parsed_date'].max()

def get_first_and_second_dates(row, col_sol, col_eth):
    d_sol = row[col_sol]
    d_eth = row[col_eth]
    
    sol_valid = pd.notna(d_sol)
    eth_valid = pd.notna(d_eth)
    
    if sol_valid and eth_valid:
        return min(d_sol, d_eth), max(d_sol, d_eth)
    elif sol_valid:
        return d_sol, pd.NaT
    elif eth_valid:
        return d_eth, pd.NaT
    else:
        return pd.NaT, pd.NaT

def plot_timeline_matrix(df, date_col_sol, date_col_eth, date_range, output_path, title):
    # 根据任意平台的第一时间和第二时间做双重排序
    df[['first_any', 'second_any']] = df.apply(
        lambda row: pd.Series(get_first_and_second_dates(row, date_col_sol, date_col_eth)), axis=1
    )
    
    df['first_any'] = pd.to_datetime(df['first_any'])
    df['second_any'] = pd.to_datetime(df['second_any'])
    
    df_sorted = df.sort_values(
        by=['first_any', 'second_any'], 
        ascending=[True, True], 
        na_position='last'
    ).reset_index(drop=True)
    
    tokens = df_sorted['token_name'].tolist()
    num_tokens = len(tokens)
    num_dates = len(date_range)
    
    grid = np.zeros((num_dates, num_tokens), dtype=int)
    
    for i, _ in enumerate(tokens):
        row = df_sorted.iloc[i]
        d_sol = row[date_col_sol]
        d_eth = row[date_col_eth]
        
        for j, d in enumerate(date_range):
            # 严格按照时间轴决定状态矩阵，制造颜色过渡渐变效果
            on_sol = pd.notna(d_sol) and pd.Timestamp(d) >= d_sol
            on_eth = pd.notna(d_eth) and pd.Timestamp(d) >= d_eth
            
            if on_sol and on_eth:
                grid[j, i] = 3
            elif on_eth:
                grid[j, i] = 2
            elif on_sol:
                grid[j, i] = 1
                
    fig, ax = plt.subplots(figsize=(18, 8))
    
    colors = ['#F0F0F0', '#14F195', '#627EEA', '#9945FF']
    cmap = ListedColormap(colors)
    
    ax.imshow(grid, aspect='auto', origin='lower', cmap=cmap, interpolation='none')
    
    ax.set_xticks(np.arange(num_tokens))
    ax.set_xticklabels(tokens, rotation=90, fontsize=5)
    
    tick_indices = np.linspace(0, num_dates - 1, 15, dtype=int)
    ax.set_yticks(tick_indices)
    ax.set_yticklabels([date_range[idx].strftime('%Y-%m-%d') for idx in tick_indices])
    
    legend_patches = [
        mpatches.Patch(color=colors[0], label='Not yet launched'),
        mpatches.Patch(color=colors[1], label='Only on Solana'),
        mpatches.Patch(color=colors[2], label='Only on Ethereum'),
        mpatches.Patch(color=colors[3], label='Active on Both')
    ]
    ax.legend(handles=legend_patches, loc='upper left', bbox_to_anchor=(1.02, 1), title="Status")
    
    plt.title(title, fontsize=14, pad=15)
    plt.ylabel('Date', fontsize=12)
    plt.xlabel('Token (Sorted by Earliest Appearance Any Chain, then Second)', fontsize=12)
    plt.tight_layout()
    plt.savefig(output_path, dpi=300)
    plt.close()

def main(argv):
    start_time = time.time()
    
    Path(FLAGS.output_excel).parent.mkdir(parents=True, exist_ok=True)
    Path(FLAGS.output_plot_mint).parent.mkdir(parents=True, exist_ok=True)
    Path(FLAGS.output_plot_transfer).parent.mkdir(parents=True, exist_ok=True)
    
    logger.info("Processing Solana folder...")
    sol_df, sol_max = process_solana_folder(FLAGS.sol_folder)
    
    logger.info("Processing Ethereum deployments (mint) file...")
    eth_mint_df, eth_mint_max = process_ethereum_file(FLAGS.eth_mint_csv, 'mint')
    
    logger.info("Processing Ethereum transactions (transfer) file...")
    eth_tx_df, eth_tx_max = process_ethereum_file(FLAGS.eth_tx_csv, 'transfer')
    
    logger.info("Performing Hybrid Merge Strategy...")
    
    # 步骤1: 以太坊内部利用 contract_address 合并（解决不同文件的联系）
    if not eth_mint_df.empty or not eth_tx_df.empty:
        if eth_mint_df.empty: 
            eth_merged = eth_tx_df
        elif eth_tx_df.empty: 
            eth_merged = eth_mint_df
        else: 
            eth_merged = pd.merge(eth_mint_df, eth_tx_df, on='contract_address', how='outer')
        
        # 提取更准确的真实代币名称（优先从交易记录提取，防止获取到 DeployProxy 等无用名字）
        if 'transfer_name' in eth_merged.columns and 'mint_name' in eth_merged.columns:
            eth_merged['raw_token_name'] = eth_merged['transfer_name'].fillna(eth_merged['mint_name'])
        elif 'transfer_name' in eth_merged.columns:
            eth_merged['raw_token_name'] = eth_merged['transfer_name']
        else:
            eth_merged['raw_token_name'] = eth_merged['mint_name']
            
        eth_merged['token_name'] = eth_merged['raw_token_name'].apply(clean_token_name)
        
        # 对齐完毕后，以清洗后的 token_name 聚合，为跨链做准备
        eth_merged = eth_merged.groupby('token_name', as_index=False).agg({
            'first_mint_eth': 'min',
            'first_transfer_eth': 'min'
        })
    else:
        eth_merged = pd.DataFrame(columns=['token_name', 'first_mint_eth', 'first_transfer_eth'])

    # 步骤2: 利用清洗后统一的 token_name (如 'BACx') 进行双链合并，完美解决不同链的映射问题
    if not sol_df.empty or not eth_merged.empty:
        if sol_df.empty: 
            merged_df = eth_merged
        elif eth_merged.empty: 
            merged_df = sol_df
        else: 
            merged_df = pd.merge(sol_df, eth_merged, on='token_name', how='outer')
    else:
        merged_df = pd.DataFrame()
        
    date_cols = ['first_mint_sol', 'first_transfer_sol', 'first_mint_eth', 'first_transfer_eth']
    
    for col in date_cols:
        if col not in merged_df.columns:
            merged_df[col] = pd.NaT
        else:
            merged_df[col] = pd.to_datetime(merged_df[col])
            
    logger.info(f"Exporting merged data to {FLAGS.output_excel}")
    merged_df_export = merged_df.copy()
    for col in date_cols:
        merged_df_export[col] = merged_df_export[col].dt.strftime('%Y-%m-%d').replace('NaT', '')
    merged_df_export.to_excel(FLAGS.output_excel, index=False)
    
    global_min_date = merged_df[date_cols].min().min()
    global_max_date = max([d for d in [sol_max, eth_mint_max, eth_tx_max] if pd.notna(d)])
    
    if pd.isna(global_min_date):
        logger.error("No valid dates found across all datasets. Plotting skipped.")
        return
        
    logger.info(f"Global Timeline: {global_min_date.strftime('%Y-%m-%d')} to {global_max_date.strftime('%Y-%m-%d')}")
    
    date_range = pd.date_range(start=global_min_date, end=global_max_date, freq='D')
    
    logger.info("Plotting First Mint Matrix...")
    plot_timeline_matrix(
        df=merged_df, 
        date_col_sol='first_mint_sol', 
        date_col_eth='first_mint_eth', 
        date_range=date_range, 
        output_path=FLAGS.output_plot_mint,
        title='First Mint Timeline Across Chains'
    )
    
    logger.info("Plotting First Transfer Matrix...")
    plot_timeline_matrix(
        df=merged_df, 
        date_col_sol='first_transfer_sol', 
        date_col_eth='first_transfer_eth', 
        date_range=date_range, 
        output_path=FLAGS.output_plot_transfer,
        title='First Transfer Timeline Across Chains'
    )
    
    logger.info(f"Task completed in {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)