import pandas as pd
import argparse
import os
import logging

def parse_args():
    parser = argparse.ArgumentParser(description="Calculate transfer gap and merge datasets.")
    parser.add_argument('--dates_file', type=str, required=True, help="Path to firstdates_xst_ondo.xlsx")
    parser.add_argument('--impact_file', type=str, required=True, help="Path to impact_sumarry.xlsx")
    parser.add_argument('--out_file', type=str, required=True, help="Path to output datesgap_xst_ondo.xlsx")
    return parser.parse_args()

def main():
    args = parse_args()

    # 1. 读取 firstdates_xst_ondo.xlsx
    logger.info(f"读取日期文件: {args.dates_file}")
    df_dates = pd.read_excel(args.dates_file)

    # 强制转换为 datetime 类型以确保计算准确
    # xst 代币对应列为 'first_transfer_sol'
    col_xst = 'first_transfer_sol'
    col_ondo = 'first_transfer_ondo'
    
    df_dates[col_xst] = pd.to_datetime(df_dates[col_xst], errors='coerce')
    df_dates[col_ondo] = pd.to_datetime(df_dates[col_ondo], errors='coerce')

    # 2. 计算 transfer_gap (如果任一为 NaT，相减结果会自动为 NaT)
    df_dates['transfer_gap'] = df_dates[col_ondo] - df_dates[col_xst]

    # 3. 读取 exclusion_impact.xlsx (路径由 bash args.impact_file 传入)
    logger.info(f"读取影响文件: {args.impact_file}")
    df_impact = pd.read_excel(args.impact_file)

    # 4. 通过 token_name 合并，并仅保留两个文件都存在的行 (inner join)
    logger.info("正在通过 'token_name' 合并数据...")
    df_merged = pd.merge(df_dates, df_impact, on='token_name', how='inner')

    # 5. 创建输出目录并导出结果
    os.makedirs(os.path.dirname(args.out_file), exist_ok=True)
    df_merged.to_excel(args.out_file, index=False)
    logger.info(f"处理完成！文件已保存至: {args.out_file}")

if __name__ == "__main__":
    main()