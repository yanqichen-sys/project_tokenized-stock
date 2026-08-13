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
flags.DEFINE_string('input_folder', 'data/cleaned/daily_liquidity', 'Folder containing daily liquidity CSVs')
flags.DEFINE_string('output_excel', 'results/liquidity_impact_summary.xlsx', 'Output Excel file for statistical summary')
flags.DEFINE_string('output_plot', 'results/trading_days_distribution.png', 'Output path for the histogram plot')

def main(argv):
    start_time = time.time()
    
    input_folder = Path(FLAGS.input_folder)
    output_excel = Path(FLAGS.output_excel)
    output_plot = Path(FLAGS.output_plot)
    
    # 确保输出目录存在
    output_excel.parent.mkdir(parents=True, exist_ok=True)
    output_plot.parent.mkdir(parents=True, exist_ok=True)
    
    if not input_folder.exists() or not input_folder.is_dir():
        logger.error(f"Input folder '{input_folder}' does not exist.")
        return

    csv_files = list(input_folder.glob('*.csv'))
    if not csv_files:
        logger.warning(f"No CSV files found in {input_folder}")
        return

    logger.info(f"Found {len(csv_files)} files. Starting analysis...")

    zero_days_count = 0
    trading_days_list = []
    summary_data = []

    # 原先的长列名
    metrics = ['turnover', 'amihud_illiquidity', 'roll_measure', 'token_volume', 
               'dollar_volume', 'tx_count', 'close_price', 'return']
    
    # 缩短列名的映射字典
    name_map = {
        'turnover': 'turnover',
        'amihud_illiquidity': 'amihud',
        'roll_measure': 'roll',
        'token_volume': 'vol',
        'dollar_volume': 'usd_vol',
        'tx_count': 'txs',
        'close_price': 'price',
        'return': 'ret'
    }
    
    thresholds = ['80', '85', '90', '95']

    for file_path in csv_files:
        try:
            df = pd.read_csv(file_path)
        except pd.errors.EmptyDataError:
            zero_days_count += 1
            continue
            
        num_days = len(df)
        
        # 统计 (1)：记录交易天数为 0 的 token，并跳过后续计算
        if num_days == 0:
            zero_days_count += 1
            continue
            
        trading_days_list.append(num_days)
        
        # 获取基础信息
        token_name = df['token_name'].iloc[0] if 'token_name' in df.columns else file_path.stem.split('_')[0]
        token_address = df['token_address'].iloc[0] if 'token_address' in df.columns else 'Unknown'
        
        # 计算该 token 所有数值列的平均值
        means = df.mean(numeric_only=True)
        
        row_data = {
            'token_name': token_name,
            'trading_days': num_days,
            'token_address': token_address
        }
        
        # 统计 (3)：计算基础均值 x 和剔除影响 z = (y-x)/x*100%
        for m in metrics:
            short_m = name_map.get(m, m)
            if m in means:
                x = means[m]
                row_data[f'{short_m}_mean'] = x
                
                # 对该测度的每一种剔除阈值进行计算
                for t in thresholds:
                    m_t = f'{m}_{t}' # 原始文件里的列名，例如：turnover_80
                    if m_t in means:
                        y = means[m_t]
                        # 避免除以 0 导致报错
                        if pd.isna(x) or x == 0:
                            row_data[f'{short_m}_{t}'] = np.nan
                        else:
                            # 修改点 (1): z = (y - x) / x * 100%
                            z = (y - x) / x * 100.0
                            # 修改点 (2): z 保持百分号输出 (保留两位小数，转为字符串)
                            row_data[f'{short_m}_{t}'] = f"{z:.2f}%"
                    else:
                        row_data[f'{short_m}_{t}'] = np.nan
            else:
                row_data[f'{short_m}_mean'] = np.nan
                for t in thresholds:
                    row_data[f'{short_m}_{t}'] = np.nan
                    
        summary_data.append(row_data)

    # ---------------- 终端输出 (1) ----------------
    logger.info("=" * 50)
    logger.info(f"Analysis Complete. Total tokens processed: {len(csv_files)}")
    logger.info(f"Number of tokens with 0 trading days: {zero_days_count}")
    logger.info(f"Number of valid tokens for summary: {len(summary_data)}")
    logger.info("=" * 50)
    
    # ---------------- 绘制直方图 (2 & 4) ----------------
    if trading_days_list:
        logger.info(f"Plotting trading days histogram to {output_plot}...")
        plt.figure(figsize=(12, 6))
        
        # 修改点 (4): 去掉 kde=True (不画核密度曲线)
        ax = sns.histplot(trading_days_list, bins=30, color='skyblue', edgecolor='black')
        
        plt.title('Frequency Distribution of Trading Days Across Tokens')
        plt.xlabel('Number of Trading Days')
        plt.ylabel('Number of Tokens')
        plt.grid(axis='y', alpha=0.75)
        
        # 修改点 (4): 让横轴的刻度划分得更加细密 (最多画40个整数刻度)，并旋转45度防重叠
        ax.xaxis.set_major_locator(MaxNLocator(integer=True, nbins=40))
        plt.xticks(rotation=45)
        
        plt.tight_layout()
        plt.savefig(output_plot, dpi=300)
        plt.close()
    
    # ---------------- 输出到 Excel (3) ----------------
    if summary_data:
        logger.info(f"Exporting liquidity impact summary to {output_excel}...")
        summary_df = pd.DataFrame(summary_data)
        
        # 按交易天数降序排序
        summary_df = summary_df.sort_values(by='trading_days', ascending=False)
        summary_df.to_excel(output_excel, index=False)

    logger.info(f"Task completed successfully in {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)