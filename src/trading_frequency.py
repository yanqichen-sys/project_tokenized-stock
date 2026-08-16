from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import time
import logging
import matplotlib.pyplot as plt
import seaborn as sns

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
flags.DEFINE_string('input_folder', 'data/raw/processed_tx', 'Folder containing raw processed tx CSVs')
flags.DEFINE_string('output_excel', 'results/trading_frequency_summary.xlsx', 'Output Excel file')
flags.DEFINE_string('output_plot_workdays', 'results/trading_freq_workdays.png', 'Output plot for workdays')
flags.DEFINE_string('output_plot_calendardays', 'results/trading_freq_calendardays.png', 'Output plot for calendar days')

def main(argv):
    start_time = time.time()
    
    input_folder = Path(FLAGS.input_folder)
    output_excel = Path(FLAGS.output_excel)
    output_plot_workdays = Path(FLAGS.output_plot_workdays)
    output_plot_calendardays = Path(FLAGS.output_plot_calendardays)
    
    output_excel.parent.mkdir(parents=True, exist_ok=True)
    output_plot_workdays.parent.mkdir(parents=True, exist_ok=True)
    
    if not input_folder.exists() or not input_folder.is_dir():
        logger.error(f"Input folder '{input_folder}' does not exist.")
        return

    csv_files = list(input_folder.glob('*.csv'))
    if not csv_files:
        logger.warning(f"No CSV files found in {input_folder}")
        return

    logger.info(f"Found {len(csv_files)} files. Extracting dates...")

    token_stats = []
    global_max_date = pd.NaT

    # 第一遍遍历：提取所有 token 的关键日期和全局最晚日期
    for file_path in csv_files:
        try:
            df = pd.read_csv(file_path)
        except pd.errors.EmptyDataError:
            continue
            
        if len(df) == 0:
            continue
            
        df['time'] = pd.to_datetime(df['time'])
        df['date'] = df['time'].dt.normalize()
        
        token_name = df['symbol'].iloc[0] if 'symbol' in df.columns and not pd.isna(df['symbol'].iloc[0]) else file_path.stem.split('_')[0]
        token_address = df['contract_address'].iloc[0] if 'contract_address' in df.columns and not pd.isna(df['contract_address'].iloc[0]) else 'Unknown'
        
        # 寻找第一笔 mint 的日期
        mints = df[df['method'] == 'mint']
        if not mints.empty:
            first_mint = mints['date'].min()
        else:
            # 如果没有 mint，以文件中出现的最早交易日期作为起点
            first_mint = df['date'].min()
            
        # 更新全局最晚日期
        max_date = df['date'].max()
        if pd.isna(global_max_date) or max_date > global_max_date:
            global_max_date = max_date
            
        # 提取有交易（transfer）的唯一日期
        transfers = df[df['method'] == 'transfer']
        trading_dates = transfers['date'].unique()
        
        token_stats.append({
            'token_name': token_name,
            'token_address': token_address,
            'first_mint_date': first_mint,
            'trading_dates': trading_dates
        })

    logger.info(f"Global max date identified as: {global_max_date.strftime('%Y-%m-%d')}")
    logger.info("Calculating trading frequencies...")

    results = []
    pct_workdays_list = []
    pct_calendar_list = []

    # 第二步：计算百分比
    for stat in token_stats:
        start_date = stat['first_mint_date']
        if pd.isna(start_date):
            continue
            
        # 总自然日个数
        total_cal_days = (global_max_date - start_date).days + 1
        
        # 总工作日个数 (np.busday_count 不包含 end_dates，因此需要往后推 1 天)
        end_date_exclusive = (global_max_date + pd.Timedelta(days=1)).date()
        total_work_days = np.busday_count(start_date.date(), end_date_exclusive)
        
        # 处理交易日期序列
        t_dates = pd.DatetimeIndex(stat['trading_dates'])
        t_dates = t_dates[(t_dates >= start_date) & (t_dates <= global_max_date)]
        
        # 有交易的自然日个数和工作日个数
        trading_cal_days = len(t_dates)
        trading_work_days = len(t_dates[t_dates.dayofweek < 5]) # 0=周一, 4=周五
        
        pct_cal = (trading_cal_days / total_cal_days * 100) if total_cal_days > 0 else 0
        pct_work = (trading_work_days / total_work_days * 100) if total_work_days > 0 else 0
        
        pct_calendar_list.append(pct_cal)
        pct_workdays_list.append(pct_work)
        
        results.append({
            'token_name': stat['token_name'],
            'token_address': stat['token_address'],
            'first_mint_date': start_date.strftime('%Y-%m-%d'),
            'total_calendar_days': total_cal_days,
            'trading_calendar_days': trading_cal_days,
            'total_business_days': total_work_days,
            'trading_business_days': trading_work_days,
            'pct_trading_calendar_days': f"{pct_cal:.2f}%",
            'pct_trading_business_days': f"{pct_work:.2f}%"
        })

    # 输出到 Excel
    logger.info(f"Exporting statistical summary to {output_excel}...")
    results_df = pd.DataFrame(results)
    # 按工作日交易频率降序排列
    results_df = results_df.sort_values(by='pct_trading_business_days', ascending=False)
    results_df.to_excel(output_excel, index=False)

    # 绘制直方图 1：工作日交易频率分布
    logger.info(f"Plotting workdays frequency to {output_plot_workdays}...")
    plt.figure(figsize=(10, 6))
    sns.histplot(pct_workdays_list, bins=20, color='coral', edgecolor='black')
    plt.title('Frequency Distribution of Trading Workdays (%)')
    plt.xlabel('Percentage of Trading Workdays (%)')
    plt.ylabel('Number of Tokens')
    plt.grid(axis='y', alpha=0.75)
    plt.tight_layout()
    plt.savefig(output_plot_workdays, dpi=300)
    plt.close()

    # 绘制直方图 2：自然日交易频率分布
    logger.info(f"Plotting calendar days frequency to {output_plot_calendardays}...")
    plt.figure(figsize=(10, 6))
    sns.histplot(pct_calendar_list, bins=20, color='skyblue', edgecolor='black')
    plt.title('Frequency Distribution of Trading Calendar Days (%)')
    plt.xlabel('Percentage of Trading Calendar Days (%)')
    plt.ylabel('Number of Tokens')
    plt.grid(axis='y', alpha=0.75)
    plt.tight_layout()
    plt.savefig(output_plot_calendardays, dpi=300)
    plt.close()

    logger.info(f"Task completed successfully in {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)