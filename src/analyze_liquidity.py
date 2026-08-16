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

    metrics = ['turnover', 'amihud_illiquidity', 'roll_measure', 'token_volume', 
               'dollar_volume', 'tx_count', 'close_price', 'return']
    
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
        
        if num_days == 0:
            zero_days_count += 1
            continue
            
        trading_days_list.append(num_days)
        
        token_name = df['token_name'].iloc[0] if 'token_name' in df.columns else file_path.stem.split('_')[0]
        token_address = df['token_address'].iloc[0] if 'token_address' in df.columns else 'Unknown'
        
        # 核心修正：将表示绝对规模和频次的变量中的 NaN 替换为 0
        # 这样 df.mean() 在计算剔除后的日均交易量时，就不会漏除分母，得到正确的下降均值
        cols_to_fill_zero = [c for c in df.columns if 'volume' in c or 'tx_count' in c or 'turnover' in c]
        df[cols_to_fill_zero] = df[cols_to_fill_zero].fillna(0)
        
        # 此时再求均值，分母对齐，计算 100% 准确
        means = df.mean(numeric_only=True)
        
        row_data = {
            'token_name': token_name,
            'trading_days': num_days,
            'token_address': token_address
        }
        
        # 计算四种口径下去除了多少百分比的 volume： 去除百分比 = (原本 - 剔除后) / 原本 * 100%
        base_vol = means.get('token_volume', np.nan)
        for t in thresholds:
            t_vol = means.get(f'token_volume_{t}', np.nan)
            if pd.notna(base_vol) and base_vol > 0 and pd.notna(t_vol):
                pct = (-base_vol + t_vol) / base_vol * 100.0
                row_data[f'vol_{t}'] = f"{pct:.2f}%"
            else:
                row_data[f'vol_{t}'] = np.nan
        
        # 继续计算原有的指标逻辑 (y - x)/x*100%
        for m in metrics:
            short_m = name_map.get(m, m)
            if m in means:
                x = means[m]
                row_data[f'{short_m}_mean'] = x
                
                for t in thresholds:
                    m_t = f'{m}_{t}'
                    if m_t in means:
                        y = means[m_t]
                        if pd.isna(x) or x == 0:
                            row_data[f'{short_m}_{t}'] = np.nan
                        else:
                            z = (y - x) / x * 100.0
                            row_data[f'{short_m}_{t}'] = f"{z:.2f}%"
                    else:
                        row_data[f'{short_m}_{t}'] = np.nan
            else:
                row_data[f'{short_m}_mean'] = np.nan
                for t in thresholds:
                    row_data[f'{short_m}_{t}'] = np.nan
                    
        summary_data.append(row_data)

    logger.info("=" * 50)
    logger.info(f"Analysis Complete. Total tokens processed: {len(csv_files)}")
    logger.info(f"Number of tokens with 0 trading days: {zero_days_count}")
    logger.info(f"Number of valid tokens for summary: {len(summary_data)}")
    logger.info("=" * 50)
    
    if trading_days_list:
        logger.info(f"Plotting trading days histogram to {output_plot}...")
        plt.figure(figsize=(12, 6))
        
        ax = sns.histplot(trading_days_list, bins=30, color='skyblue', edgecolor='black')
        
        plt.title('Frequency Distribution of Trading Days Across Tokens')
        plt.xlabel('Number of Trading Days')
        plt.ylabel('Number of Tokens')
        plt.grid(axis='y', alpha=0.75)
        
        ax.xaxis.set_major_locator(MaxNLocator(integer=True, nbins=40))
        plt.xticks(rotation=45)
        
        plt.tight_layout()
        plt.savefig(output_plot, dpi=300)
        plt.close()
    
    if summary_data:
        logger.info(f"Exporting liquidity impact summary to {output_excel}...")
        summary_df = pd.DataFrame(summary_data)
        
        summary_df = summary_df.sort_values(by='trading_days', ascending=False)
        summary_df.to_excel(output_excel, index=False)

    logger.info(f"Task completed successfully in {(time.time() - start_time):.2f} seconds.")

if __name__ == "__main__":
    app.run(main)
