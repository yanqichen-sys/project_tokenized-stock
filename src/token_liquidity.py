from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import time
import logging
import warnings

# 忽略计算 Roll measure 时因价格无变化导致的 numpy 协方差警告
warnings.filterwarnings('ignore', category=RuntimeWarning)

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
flags.DEFINE_string('input_folder', 'data/cleaned/net_tx', 'Folder containing merged net tx CSVs')
flags.DEFINE_string('ratio_folder', 'data/cleaned/net_tx/intermediary_ratio', 'Folder containing intermediary ratio CSVs')
flags.DEFINE_string('output_folder', 'data/cleaned/daily_liquidity', 'Output folder for daily liquidity CSVs')

def calculate_intraday_roll(price_series):
    """计算日内 Roll Measure: 2 * sqrt(-Cov(dP_t, dP_{t-1}))"""
    prices = price_series.dropna().values
    if len(prices) < 3:
        return np.nan
        
    dp = np.diff(prices)
    if len(dp) < 2:
        return np.nan
        
    if np.all(dp == 0):
        return 0.0
        
    cov_matrix = np.cov(dp[:-1], dp[1:])
    if cov_matrix.shape == (2, 2):
        cov = cov_matrix[0, 1]
    else:
        return np.nan
        
    if cov < 0:
        return 2 * np.sqrt(-cov)
    else:
        return 0.0

def compute_liquidity_metrics(transfers, daily_supply, suffix=""):
    """
    核心测度计算封装函数，支持传入 suffix 生成诸如 _80, _85 的列名
    """
    if transfers.empty:
        # 如果剔除后完全没有数据，返回一个空的 DataFrame (只有列名)
        cols = ['date', 'total_supply', 'turnover', 'amihud_illiquidity', 'roll_measure', 
                'token_volume', 'dollar_volume', 'tx_count', 'close_price', 'return']
        if suffix:
            rename_dict = {c: f"{c}_{suffix}" for c in cols if c != 'date' and c != 'total_supply'}
            cols = ['date'] + list(rename_dict.values())
        return pd.DataFrame(columns=cols)

    else:
        # 常规聚合计算，此时 groupby 出来的日期就是只有有效交易的日期
        daily_stats = transfers.groupby('date').agg(
            token_volume=('volume', 'sum'),
            dollar_volume=('value', 'sum'),
            tx_count=('transaction_hash', 'nunique'),
            close_price=('price', 'last') 
        ).reset_index()
        
        roll_series = transfers.groupby('date')['price'].apply(calculate_intraday_roll).reset_index(name='roll_measure')
        daily_stats = pd.merge(daily_stats, roll_series, on='date', how='left')
        
        # 移除了 pd.merge(dates_df, daily_stats...) 的强行对齐步骤
        
        # 直接合并 Supply 数据
        daily_stats = pd.merge(daily_stats, daily_supply, on='date', how='left')
        # 如果某些交易日期没有对应的 supply，则用前向/后向填充
        daily_stats['total_supply'] = daily_stats['total_supply'].ffill().bfill()
        
        # 流动性测度计算
        daily_stats['turnover'] = np.where(daily_stats['total_supply'] > 0, 
                                           daily_stats['token_volume'] / daily_stats['total_supply'], 
                                           np.nan)
        daily_stats['return'] = daily_stats['close_price'].pct_change()
        daily_stats['amihud_illiquidity'] = daily_stats['return'].abs() / (daily_stats['dollar_volume'] + 1e-8)

    # 重命名输出列
    cols_to_rename = ['turnover', 'amihud_illiquidity', 'roll_measure', 'token_volume', 
                      'dollar_volume', 'tx_count', 'close_price', 'return']
    
    if suffix:
        rename_dict = {c: f"{c}_{suffix}" for c in cols_to_rename}
        daily_stats = daily_stats.rename(columns=rename_dict)
        # 带后缀的版本只返回被改名的特定列和 date 进行后续 join
        return daily_stats[['date'] + list(rename_dict.values())]
    else:
        # Base 版本完整返回，包括 total_supply
        return daily_stats[['date', 'total_supply'] + cols_to_rename]


def main(argv):
    start_time = time.time()
    
    input_folder = Path(FLAGS.input_folder)
    ratio_folder = Path(FLAGS.ratio_folder)
    out_dir = Path(FLAGS.output_folder)
    out_dir.mkdir(parents=True, exist_ok=True)
    
    if not input_folder.exists() or not input_folder.is_dir():
        logger.error(f"Input folder '{input_folder}' does not exist.")
        return

    net_csv_files = list(input_folder.glob('*.csv'))
    if not net_csv_files:
        logger.warning(f"No CSV files found in {input_folder}")
        return

    # ================= 循环处理每个 Token =================
    for net_csv_path in net_csv_files:
        filename = net_csv_path.name
        # 1. 获取第一个 "_" 前的字符作为 Token Name
        token_name = filename.split('_')[0]
        logger.info(f"========== Processing Token: {token_name} ==========")
        
        # 2. 定位对应的 Passthrough Ratio 文件
        ratio_filename = f"{token_name}_processed_net_passthrough_ratio.csv"
        ratio_csv_path = ratio_folder / ratio_filename
        
        if not ratio_csv_path.exists():
            logger.warning(f"Ratio file NOT found: {ratio_csv_path}. Skipping this token.")
            continue

        # 加载数据 (增加对空文件的处理)
        try:
            df = pd.read_csv(net_csv_path)
        except pd.errors.EmptyDataError:
            logger.warning(f"Net TX file is empty: {net_csv_path}. Skipping this token.")
            continue

        try:
            ratio_df = pd.read_csv(ratio_csv_path)
        except pd.errors.EmptyDataError:
            logger.warning(f"Ratio file is empty: {ratio_csv_path}. Will compute base liquidity only (no threshold filtering).")
            # 如果为空，创建一个包含预期列的空 DataFrame，避免下面 target_col 逻辑报错
            ratio_df = pd.DataFrame(columns=['address', 'intermediary_vol_ratio_5m_exact_price', 'vol_ratio_15m_exact_price'])
        
        # 清理并转换时间列为日期频次
        df['time'] = pd.to_datetime(df['time'])
        df['date'] = df['time'].dt.normalize()
        
        token_address = df['contract_address'].dropna().iloc[0] if 'contract_address' in df.columns and not df['contract_address'].dropna().empty else 'Unknown'
        
        # ================== 提取 Supply ==================
        supply_df = df[df['method'].isin(['mint', 'burn'])].copy()
        supply_df['volume'] = pd.to_numeric(supply_df['volume'], errors='coerce').fillna(0)
        supply_df['supply_change'] = np.where(supply_df['method'] == 'mint', supply_df['volume'], -supply_df['volume'])
        daily_supply_change = supply_df.groupby('date')['supply_change'].sum().reset_index()
        
        all_dates = pd.DataFrame({'date': pd.date_range(start=df['date'].min(), end=df['date'].max(), freq='D')})
        daily_supply = pd.merge(all_dates, daily_supply_change, on='date', how='left').fillna(0)
        daily_supply['total_supply'] = daily_supply['supply_change'].cumsum()
        daily_supply = daily_supply[['date', 'total_supply']]
                
        # ================== 提取 Transfers ==================
        transfers_base = df[df['method'] == 'transfer'].copy()
        transfers_base['volume'] = pd.to_numeric(transfers_base['volume'], errors='coerce').fillna(0)
        transfers_base['value'] = pd.to_numeric(transfers_base['value'], errors='coerce').fillna(0)
        
        # ===== 新增：删去 value 为负数的异常记录 =====
        initial_len = len(transfers_base)
        transfers_base = transfers_base[transfers_base['value'] >= 0]
        if len(transfers_base) < initial_len:
            logger.info(f"[{token_name}] Removed {initial_len - len(transfers_base)} records with negative value.")
        # ============================================

        transfers_base['price'] = np.where(transfers_base['volume'] > 0, transfers_base['value'] / transfers_base['volume'], np.nan)
        transfers_base = transfers_base.sort_values(by=['date', 'time'])
        
        # ================== 基础计算 (Base) ==================
        logger.info(f"[{token_name}] Computing base liquidity...")
        final_df = compute_liquidity_metrics(transfers_base, daily_supply, suffix="")
        
        # 兼容性处理：尝试获取 prompt 中指定的 15m 列，如果没有则回退至 5m (以前的版本)
        target_col = 'vol_ratio_15m_exact_price'
        if target_col not in ratio_df.columns:
            fallback_col = 'intermediary_vol_ratio_5m_exact_price'
            if fallback_col in ratio_df.columns:
                target_col = fallback_col
            else:
                logger.warning(f"Could not find exact_price ratio column in {ratio_filename}, skipping threshold compute.")
                target_col = None

        # ================== 动态阈值剔除与计算 ==================
        if target_col:
            thresholds = [0.8, 0.85, 0.9, 0.95]
            suffixes = ['80', '85', '90', '95']
            
            for thresh, suff in zip(thresholds, suffixes):
                logger.info(f"[{token_name}] Computing liquidity with threshold > {thresh} ({target_col})...")
                # 寻找触碰阈值的节点
                bad_addrs = ratio_df[ratio_df[target_col] > thresh]['address'].tolist()
                
                # 从 transfer 中剔除上述节点(无论充当发出方还是接收方)
                mask_from = transfers_base['from_address'].isin(bad_addrs)
                mask_to = transfers_base['to_address'].isin(bad_addrs)
                filtered_transfers = transfers_base[~(mask_from | mask_to)].copy()
                
                # 计算并合并该阈值的带后缀 Dataframe
                thresh_stats = compute_liquidity_metrics(filtered_transfers, daily_supply, suffix=suff)
                final_df = pd.merge(final_df, thresh_stats, on='date', how='left')
        
        # ================== 插入 Metadata ==================
        final_df.insert(1, 'token_name', token_name)
        final_df.insert(2, 'token_address', token_address)
        
        # 输出到 CSV
        output_csv = out_dir / f"{token_name}_daily_liquidity.csv"
        logger.info(f"[{token_name}] Exporting ({len(final_df)} days) to {output_csv}...")
        final_df.to_csv(output_csv, index=False)

    logger.info(f"All Jobs Done. Total Time: {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)