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
flags.DEFINE_string('input_folder', 'results/tx_merged_stats', 'Path to folder containing merged csv files')
flags.DEFINE_string('output_folder', 'results/tx_merged_stats', 'Output folder for intermediary ratios')

def calculate_min_dt(ins_vol, ins_time, ins_price, outs_vol, outs_time, outs_price):
    """
    定位金额误差 <1% 的反向交易时间差，同时额外计算 Price 严格一致的时间差
    """
    lower_bounds = np.searchsorted(outs_vol, ins_vol * 0.99, side='left')
    upper_bounds = np.searchsorted(outs_vol, ins_vol / 0.99, side='right')
    
    min_dts_any = np.full(len(ins_vol), np.inf)
    min_dts_exact = np.full(len(ins_vol), np.inf)
    
    for i in range(len(ins_vol)):
        lb, ub = lower_bounds[i], upper_bounds[i]
        if lb < ub:
            valid_outs_time = outs_time[lb:ub]
            valid_outs_price = outs_price[lb:ub]
            
            # 条件 1：仅仅金额满足 <1% 误差的时间差
            min_dts_any[i] = np.min(np.abs(valid_outs_time - ins_time[i]))
            
            # 条件 2：金额相近 且 Price 严格相同的时间差 
            # (使用 np.isclose 处理浮点数可能存在的第十位小数误差)
            exact_mask = np.isclose(valid_outs_price, ins_price[i], rtol=1e-8, atol=1e-8)
            if np.any(exact_mask):
                min_dts_exact[i] = np.min(np.abs(valid_outs_time[exact_mask] - ins_time[i]))
                
    return min_dts_any / 60.0, min_dts_exact / 60.0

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
        # 针对每个输入文件，输出名称增加 _passthrough_ratio 后缀
        output_combined_csv = out_dir / f"{stem}_passthrough_ratio.csv"
        
        logger.info(f"========== Processing {input_file.name} ==========")
        logger.info(f"Loading data from {input_file}...")
        if input_file.suffix.lower() == '.csv':
            df = pd.read_csv(input_file)
        else:
            df = pd.read_excel(input_file)
            
        if 'Unnamed: 0' in df.columns:
            df = df.drop(columns=['Unnamed: 0'])
            
        df = df[df['method'] == 'transfer'].copy()
        df['time_sec'] = pd.to_datetime(df['time']).astype('int64') // 10**9
        
        # 安全计算 price = value / volume，防止除以 0 的极少情况报错
        df['value'] = pd.to_numeric(df['value'], errors='coerce').fillna(0)
        df['volume'] = pd.to_numeric(df['volume'], errors='coerce').fillna(0)
        df['price'] = np.where(df['volume'] > 0, df['value'] / df['volume'], 0)
        
        logger.info("Transforming records to double-entry ledger format...")
        in_records = df[['to_address', 'time_sec', 'volume', 'price']].rename(columns={'to_address': 'account'})
        in_records['is_in'] = True
        
        out_records = df[['from_address', 'time_sec', 'volume', 'price']].rename(columns={'from_address': 'account'})
        out_records['is_in'] = False
        
        all_records = pd.concat([in_records, out_records])
        all_records = all_records.sort_values(['account', 'volume']).reset_index(drop=True)
        
        logger.info("Calculating closest match time delta for all transactions...")
        min_dt_any_list = []
        min_dt_exact_list = []
        
        for account, group in all_records.groupby('account'):
            ins = group[group['is_in']]
            outs = group[~group['is_in']]
            
            ins_min_dt_any = np.full(len(ins), np.inf)
            ins_min_dt_exact = np.full(len(ins), np.inf)
            outs_min_dt_any = np.full(len(outs), np.inf)
            outs_min_dt_exact = np.full(len(outs), np.inf)
            
            if len(ins) > 0 and len(outs) > 0:
                ins_vol, ins_time, ins_price = ins['volume'].values, ins['time_sec'].values, ins['price'].values
                outs_vol, outs_time, outs_price = outs['volume'].values, outs['time_sec'].values, outs['price'].values
                
                ins_min_dt_any, ins_min_dt_exact = calculate_min_dt(ins_vol, ins_time, ins_price, outs_vol, outs_time, outs_price)
                outs_min_dt_any, outs_min_dt_exact = calculate_min_dt(outs_vol, outs_time, outs_price, ins_vol, ins_time, ins_price)
                
            min_dt_any_list.extend(ins_min_dt_any.tolist())
            min_dt_any_list.extend(outs_min_dt_any.tolist())
            min_dt_exact_list.extend(ins_min_dt_exact.tolist())
            min_dt_exact_list.extend(outs_min_dt_exact.tolist())
            
        sorted_idx = []
        for account, group in all_records.groupby('account'):
            ins = group[group['is_in']]
            outs = group[~group['is_in']]
            sorted_idx.extend(ins.index.tolist())
            sorted_idx.extend(outs.index.tolist())
            
        all_records.loc[sorted_idx, 'min_dt_any'] = min_dt_any_list
        all_records.loc[sorted_idx, 'min_dt_exact'] = min_dt_exact_list
        
        logger.info("Aggregating statistics for combined output...")
        
        results_combined = []
        
        grouped = all_records.groupby('account')
        target_times = [1, 3, 5]
        
        for account, group in grouped:
            total_vol = group['volume'].sum()
            total_count = len(group)
            
            if total_vol == 0 or total_count == 0:
                continue
                
            # 记录基础列：账户、总交易额、总次数
            row = {
                'address': account,
                'total_volume': total_vol,
                'total_tx_count': total_count
            }
            
            # 计算 1m, 3m, 5m (仅关注金额近似)
            for t in target_times:
                is_inter_any = group['min_dt_any'] <= t
                row[f'vol_ratio_{t}m'] = group.loc[is_inter_any, 'volume'].sum() / total_vol
                row[f'tx_ratio_{t}m'] = is_inter_any.sum() / total_count
                
            # 计算 5m 且 Price 严格一致
            is_inter_exact = group['min_dt_exact'] <= 15
            row['vol_ratio_15m_exact_price'] = group.loc[is_inter_exact, 'volume'].sum() / total_vol
            row['tx_ratio_15m_exact_price'] = is_inter_exact.sum() / total_count
                
            results_combined.append(row)
            
        df_combined = pd.DataFrame(results_combined)
        
        # 依据 15m_exact_price 的 Volume 占比降序排列
        if not df_combined.empty:
            df_combined = df_combined.sort_values(by='vol_ratio_15m_exact_price', ascending=False)
        
        logger.info(f"Saving combined report to: {output_combined_csv}")
        df_combined.to_csv(output_combined_csv, index=False)
        
    logger.info(f"All files processed. Total Time: {(time.time()-start_time):.2f} sec")

if __name__ == "__main__":
    app.run(main)