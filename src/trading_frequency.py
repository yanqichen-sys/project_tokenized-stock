from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import time
import logging
import matplotlib.pyplot as plt
import seaborn as sns
from matplotlib.ticker import MaxNLocator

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
flags.DEFINE_string('input_folder', 'data/raw/processed_tx', 'Folder containing processed tx CSVs')
flags.DEFINE_string('output_excel', 'results/trading_frequency/summary.xlsx', 'Output Excel file for statistical summary')
flags.DEFINE_string('output_plot_workdays', 'results/trading_frequency/trading_freq_workdays.png', 'Output path for workday frequency plot')
flags.DEFINE_string('output_plot_calendardays', 'results/trading_frequency/trading_freq_calendardays.png', 'Output path for calendar day frequency plot')

def main(argv):
    start_time = time.time()
    
    input_folder = Path(FLAGS.input_folder)
    output_excel = Path(FLAGS.output_excel)
    output_plot_workdays = Path(FLAGS.output_plot_workdays)
    output_plot_calendardays = Path(FLAGS.output_plot_calendardays)
    
    # 确保所有输出路径的父目录存在
    output_excel.parent.mkdir(parents=True, exist_ok=True)
    output_plot_workdays.parent.mkdir(parents=True, exist_ok=True)
    output_plot_calendardays.parent.mkdir(parents=True, exist_ok=True)
    
    if not input_folder.exists() or not input_folder.is_dir():
        logger.error(f"Input folder '{input_folder}' does not exist.")
        return

    csv_files = list(input_folder.glob('*.csv'))
    if not csv_files:
        logger.warning(f"No CSV files found in {input_folder}")
        return

    logger.info(f"Found {len(csv_files)} files. Starting Phase 1: finding global cutoff date...")

    tokens_info = []
    global_max_date = pd.to_datetime('1970-01-01').date()
    zero_days_count = 0

    # 阶段1：读取所有文件，寻找首次 mint 日期并确认全局最晚日期（截止爬取时间）
    for file_path in csv_files:
        try:
            df = pd.read_csv(file_path)
        except pd.errors.EmptyDataError:
            zero_days_count += 1
            continue
            
        if len(df) == 0:
            zero_days_count += 1
            continue
            
        # 探测日期列
        date_col = next((col for col in ['date', 'block_timestamp', 'timestamp', 'Time', 'time'] 
                         if col.lower() in [c.lower() for c in df.columns]), None)
        
        if date_col:
            date_col = next(col for col in df.columns if col.lower() == date_col.lower())
        else:
            for col in df.columns:
                if 'date' in col.lower() or 'time' in col.lower():
                    date_col = col
                    break
        
        if not date_col:
            logger.warning(f"Could not identify date column in {file_path.name}. Skipping.")
            continue

        # 解析日期
        df['parsed_date'] = pd.to_datetime(df[date_col]).dt.date
        
        token_name = df['token_name'].iloc[0] if 'token_name' in df.columns else file_path.stem.split('_')[0]
        token_address = df['token_address'].iloc[0] if 'token_address' in df.columns else 'Unknown'
        
        unique_dates = df['parsed_date'].dropna().unique()
        if len(unique_dates) == 0:
            zero_days_count += 1
            continue
            
        first_mint_date = unique_dates.min()
        file_max_date = unique_dates.max()
        
        if file_max_date > global_max_date:
            global_max_date = file_max_date
            
        tokens_info.append({
            'token_name': token_name,
            'token_address': token_address,
            'first_mint_date': first_mint_date,
            'unique_dates': unique_dates
        })

    logger.info(f"Global cutoff date determined as: {global_max_date}")
    logger.info("Starting Phase 2: calculating workday and calendar day ratios...")

    # 阶段2：基于全局截止时间，计算有交易的工作日和自然日的比例
    summary_data = []
    workday_ratios = []
    calendar_ratios = []
    
    for info in tokens_info:
        first_mint_date = info['first_mint_date']
        unique_dates = info['unique_dates']
        
        # --- 自然日计算逻辑 ---
        # 1. 总自然日 = (全局截止日期 - 首次 mint 日期) 包含首尾，所以 +1
        total_calendar_days = (global_max_date - first_mint_date).days + 1
        # 2. 有交易的日总数 = unique_dates 的长度
        trading_calendar_days = len(unique_dates)
        
        # --- 工作日计算逻辑 ---
        # 1. 总工作日: 使用 np.busday_count (左闭右开区间，所以结束日期 +1 天)
        start_date_np = np.datetime64(first_mint_date)
        end_date_np = np.datetime64(global_max_date) + np.timedelta64(1, 'D')
        total_workdays = np.busday_count(start_date_np, end_date_np)
        
        # 2. 有交易的工作日总数: 统计 unique_dates 中属于周一到周五(0-4)的日子
        trading_workdays = sum(1 for d in unique_dates if d.weekday() < 5)
        
        # --- 计算比例 ---
        workday_ratio = (trading_workdays / total_workdays) if total_workdays > 0 else 0
        calendar_ratio = (trading_calendar_days / total_calendar_days) if total_calendar_days > 0 else 0
        
        workday_ratios.append(workday_ratio * 100)
        calendar_ratios.append(calendar_ratio * 100)
        
        summary_data.append({
            'token_name': info['token_name'],
            'token_address': info['token_address'],
            'first_mint_date': first_mint_date.strftime('%Y-%m-%d'),
            
            'trading_workdays': trading_workdays,
            'total_workdays': total_workdays,
            'workday_ratio': workday_ratio,
            'workday_ratio_fmt': f"{workday_ratio * 100:.2f}%",
            
            'trading_calendar_days': trading_calendar_days,
            'total_calendar_days': total_calendar_days,
            'calendar_day_ratio': calendar_ratio,
            'calendar_day_ratio_fmt': f"{calendar_ratio * 100:.2f}%"
        })

    logger.info("=" * 50)
    logger.info(f"Analysis Complete. Total tokens processed: {len(csv_files)}")
    logger.info(f"Number of tokens with 0 valid dates: {zero_days_count}")
    logger.info(f"Number of valid tokens for summary: {len(summary_data)}")
    logger.info("=" * 50)
    
    if summary_data:
        # 绘制并保存第一张图：工作日交易比例
        logger.info(f"Plotting workday frequency histogram to {output_plot_workdays}...")
        plt.figure(figsize=(10, 6))
        ax1 = sns.histplot(workday_ratios, bins=30, color='skyblue', edgecolor='black')
        plt.title('Frequency Distribution: Workday Trading Ratios')
        plt.xlabel('Workday Trading Ratio (%)')
        plt.ylabel('Number of Tokens')
        plt.grid(axis='y', alpha=0.75)
        ax1.yaxis.set_major_locator(MaxNLocator(integer=True))
        plt.tight_layout()
        plt.savefig(output_plot_workdays, dpi=300)
        plt.close()
        
        # 绘制并保存第二张图：自然日交易比例
        logger.info(f"Plotting calendar day frequency histogram to {output_plot_calendardays}...")
        plt.figure(figsize=(10, 6))
        ax2 = sns.histplot(calendar_ratios, bins=30, color='lightcoral', edgecolor='black')
        plt.title('Frequency Distribution: Calendar Day Trading Ratios')
        plt.xlabel('Calendar Day Trading Ratio (%)')
        plt.ylabel('Number of Tokens')
        plt.grid(axis='y', alpha=0.75)
        ax2.yaxis.set_major_locator(MaxNLocator(integer=True))
        plt.tight_layout()
        plt.savefig(output_plot_calendardays, dpi=300)
        plt.close()
        
        # 导出 Excel 总结
        logger.info(f"Exporting summary to {output_excel}...")
        summary_df = pd.DataFrame(summary_data)
        
        # 排序：以工作日交易比例为主进行降序
        summary_df = summary_df.sort_values(by='workday_ratio', ascending=False)
        # 去掉原有的浮点数列，重命名格式化数列
        summary_df = summary_df.drop(columns=['calendar_day_ratio', 'workday_ratio'])
        summary_df = summary_df.rename(columns={
            'calendar_day_ratio_fmt': 'calendar_day_ratio',
            'workday_ratio_fmt': 'workday_ratio'
        })
        
        summary_df.to_excel(output_excel, index=False)

    logger.info(f"Task completed successfully in {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)
