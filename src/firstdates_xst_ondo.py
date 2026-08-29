import pandas as pd
import numpy as np
import matplotlib.pyplot as plt
import argparse
import os

def parse_args():
    parser = argparse.ArgumentParser(description="Merge Ondo transactions and plot listing dates.")
    parser.add_argument('--ondo_csv', type=str, required=True, help="Path to Ondo transactions CSV")
    parser.add_argument('--prev_xlsx', type=str, required=True, help="Path to previous firstdates_xst.xlsx")
    parser.add_argument('--out_xlsx', type=str, required=True, help="Output path for updated xlsx")
    parser.add_argument('--out_dir', type=str, required=True, help="Directory to save the plots")
    return parser.parse_args()

def process_ondo_data(ondo_path):
    df = pd.read_csv(ondo_path)
    
    # 自动定位日期列
    date_col = next((c for c in df.columns if 'date' in c.lower() or 'time' in c.lower()), None)
    if date_col:
        df[date_col] = pd.to_datetime(df[date_col], errors='coerce')
        
    # 自动定位 Token 列并提取 stock_name (去除结尾的 'on')
    df['stock_name'] = df['symbol'].astype(str).str.replace(r'on$', '', regex=True)
    
    # 自动定位 Method 列
    method_col = 'Method' if 'Method' in df.columns else next((c for c in df.columns if 'method' in c.lower()), None)
    df[method_col] = df[method_col].astype(str).str.lower()

    # 提取 first_mint_ondo 和 first_transfer_ondo
    mint_df = df[df[method_col].str.contains('mint', na=False)]
    first_mint = mint_df.groupby('stock_name')[date_col].min().rename('first_mint_ondo')

    transfer_df = df[df[method_col].str.contains('transfer', na=False)]
    first_transfer = transfer_df.groupby('stock_name')[date_col].min().rename('first_transfer_ondo')

    ondo_res = pd.concat([first_mint, first_transfer], axis=1).reset_index()
    return ondo_res

# =======================
# 画图模块：通用辅助函数
# =======================
def draw_subplot(ax, df_sub, col_sol, col_ondo, sort_desc, min_y, top_date):
    """用于在指定的 ax (子图) 上绘制双线逻辑"""
    if df_sub.empty:
        ax.text(0.5, 0.5, 'No Tokens matching this criteria', ha='center', va='center', fontsize=12)
        ax.set_xticks([]); ax.set_yticks([])
        return
        
    x = np.arange(len(df_sub))
    y_sol = df_sub[col_sol].fillna(top_date)
    y_ondo = df_sub[col_ondo].fillna(top_date)
    
    ax.plot(x, y_sol, label="xstock (sol)", color='#1f77b4', linewidth=2.5, drawstyle='steps-mid')
    ax.plot(x, y_ondo, label="ondo(eth)", color='#ff7f0e', linewidth=2.5, drawstyle='steps-mid')
    
    ax.axhline(y=top_date, color='grey', linestyle='--', alpha=0.5)
    ax.text(0, top_date + pd.Timedelta(days=2), 'Never Listed', color='grey', verticalalignment='bottom')
    
    ax.set_xticks(x)
    ax.set_xticklabels(df_sub['stock_name'], rotation=90, fontsize=9)
    ax.set_xlim(-1, len(df_sub))
    ax.set_ylim(min_y - pd.Timedelta(days=15), top_date + pd.Timedelta(days=20))
    
    ax.set_title(sort_desc, fontsize=12, fontweight='bold')
    ax.set_ylabel('Timeline')
    ax.legend(loc='lower right')

# =======================
# 画图模块：1. 原始三线图
# =======================
def plot_three_lines(df, cols, title, out_path):
    df = df.copy() 
    for col in cols:
        df[col] = pd.to_datetime(df[col], errors='coerce')

    valid_counts = df[cols].notna().sum().sort_values(ascending=False)
    ordered_cols = valid_counts.index.tolist()
    
    df_plot = df.dropna(subset=ordered_cols, how='all').copy()
    if df_plot.empty: return
    
    df_plot = df_plot.sort_values(by=ordered_cols, na_position='last').reset_index(drop=True)
    
    max_date = df_plot[ordered_cols].max().max()
    if pd.isna(max_date): max_date = pd.Timestamp.now()
    top_date = max_date + pd.Timedelta(days=60)
    
    fig, ax = plt.subplots(figsize=(16, 8))
    x = np.arange(len(df_plot))
    colors = ['#1f77b4', '#ff7f0e', '#2ca02c'] 
    
    for idx, col in enumerate(ordered_cols):
        y = df_plot[col].fillna(top_date)
        platform_name = col.split('_')[-1].upper() 
        ax.plot(x, y, label=f"{platform_name}", color=colors[idx % len(colors)], 
                linewidth=2.5, drawstyle='steps-mid') 
    
    ax.axhline(y=top_date, color='grey', linestyle='--', alpha=0.5)
    ax.text(0, top_date + pd.Timedelta(days=2), 'Never Listed', color='grey', verticalalignment='bottom')

    ax.set_xticks(x)
    ax.set_xticklabels(df_plot['stock_name'], rotation=90, fontsize=9)
    ax.set_xlim(-1, len(df_plot))
    ax.set_ylim(df_plot[ordered_cols].min().min() - pd.Timedelta(days=15), top_date + pd.Timedelta(days=20))
    
    ax.set_title(title, fontsize=14, fontweight='bold')
    ax.set_ylabel('Timeline (Future is UP)')
    ax.legend(loc='lower right')
    
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()

# =======================
# 画图模块：2. 新增双线图 (第一、第二张)
# =======================
def plot_two_lines(df, col_sol, col_ondo, title, out_path):
    df_plot = df.copy()
    df_plot[col_sol] = pd.to_datetime(df_plot[col_sol], errors='coerce')
    df_plot[col_ondo] = pd.to_datetime(df_plot[col_ondo], errors='coerce')
    
    df_plot = df_plot.dropna(subset=[col_sol, col_ondo], how='all').copy()
    if df_plot.empty: return
    
    df_plot = df_plot.sort_values(by=[col_sol, col_ondo], na_position='last').reset_index(drop=True)
    
    max_date = df_plot[[col_sol, col_ondo]].max().max()
    if pd.isna(max_date): max_date = pd.Timestamp.now()
    top_date = max_date + pd.Timedelta(days=60)
    
    fig, ax = plt.subplots(figsize=(16, 8))
    draw_subplot(ax, df_plot, col_sol, col_ondo, "", df_plot[[col_sol, col_ondo]].min().min(), top_date)
    
    ax.set_title(title, fontsize=14, fontweight='bold')
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()

# =======================
# 画图模块：3. 新增拆分对比图 1x2 (第三、第四张)
# =======================
def plot_split_subplots(df, col_sol, col_ondo, title, out_path):
    df_plot = df.copy()
    df_plot[col_sol] = pd.to_datetime(df_plot[col_sol], errors='coerce')
    df_plot[col_ondo] = pd.to_datetime(df_plot[col_ondo], errors='coerce')
    
    df_plot = df_plot.dropna(subset=[col_sol, col_ondo], how='all').copy()
    if df_plot.empty: return
    
    max_date = df_plot[[col_sol, col_ondo]].max().max()
    if pd.isna(max_date): max_date = pd.Timestamp.now()
    top_date = max_date + pd.Timedelta(days=60)
    
    min_y = df_plot[[col_sol, col_ondo]].min().min()
    if pd.isna(min_y): min_y = top_date - pd.Timedelta(days=100)
    
    ser_sol = df_plot[col_sol].fillna(top_date)
    ser_ondo = df_plot[col_ondo].fillna(top_date)
    mask_before = ser_sol <= ser_ondo 
    
    df_left = df_plot[mask_before].copy().sort_values(by=[col_sol, col_ondo], na_position='last').reset_index(drop=True)
    df_right = df_plot[~mask_before].copy().sort_values(by=[col_ondo, col_sol], na_position='last').reset_index(drop=True)
    
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(24, 8))
    
    draw_subplot(ax1, df_left, col_sol, col_ondo, "Tokens: sol <= ondo", min_y, top_date)
    draw_subplot(ax2, df_right, col_sol, col_ondo, "Tokens: sol > ondo", min_y, top_date)
    
    fig.suptitle(title, fontsize=16, fontweight='bold')
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()

# =======================
# 画图模块：4. 综合大图 2x2 (第五张图)
# =======================
def plot_combined_grid(df, m_sol, m_ondo, t_sol, t_ondo, title, out_path):
    fig, axs = plt.subplots(2, 2, figsize=(24, 16))
    
    def prepare_and_draw_row(ax_left, ax_right, col_sol, col_ondo, row_prefix):
        df_plot = df.copy()
        df_plot[col_sol] = pd.to_datetime(df_plot[col_sol], errors='coerce')
        df_plot[col_ondo] = pd.to_datetime(df_plot[col_ondo], errors='coerce')
        df_plot = df_plot.dropna(subset=[col_sol, col_ondo], how='all').copy()
        
        if df_plot.empty:
            ax_left.axis('off'); ax_right.axis('off')
            return
            
        max_date = df_plot[[col_sol, col_ondo]].max().max()
        if pd.isna(max_date): max_date = pd.Timestamp.now()
        top_date = max_date + pd.Timedelta(days=60)
        
        min_y = df_plot[[col_sol, col_ondo]].min().min()
        if pd.isna(min_y): min_y = top_date - pd.Timedelta(days=100)
        
        ser_sol = df_plot[col_sol].fillna(top_date)
        ser_ondo = df_plot[col_ondo].fillna(top_date)
        mask_before = ser_sol <= ser_ondo 
        
        df_left = df_plot[mask_before].copy().sort_values(by=[col_sol, col_ondo], na_position='last').reset_index(drop=True)
        df_right = df_plot[~mask_before].copy().sort_values(by=[col_ondo, col_sol], na_position='last').reset_index(drop=True)
        
        draw_subplot(ax_left, df_left, col_sol, col_ondo, f"{row_prefix}: sol <= ondo", min_y, top_date)
        draw_subplot(ax_right, df_right, col_sol, col_ondo, f"{row_prefix}: sol > ondo", min_y, top_date)

    if m_sol and m_ondo: prepare_and_draw_row(axs[0, 0], axs[0, 1], m_sol, m_ondo, "[MINT]")
    if t_sol and t_ondo: prepare_and_draw_row(axs[1, 0], axs[1, 1], t_sol, t_ondo, "[TRANSFER]")

    fig.suptitle(title, fontsize=20, fontweight='bold')
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()

# =======================
# 画图模块：5. Mint为主轴叠加Transfer虚线 (第六张图)
# =======================
def plot_mint_with_transfer_overlay(df, m_sol, m_ondo, t_sol, t_ondo, title, out_path):
    df_plot = df.copy()
    # 转换全部需要用到的列为 datetime
    for col in [m_sol, m_ondo, t_sol, t_ondo]:
        df_plot[col] = pd.to_datetime(df_plot[col], errors='coerce')
        
    # 【核心逻辑】：只根据 Mint 数据进行筛选，因为要完全保留图3的排列和代币集合
    df_plot = df_plot.dropna(subset=[m_sol, m_ondo], how='all').copy()
    if df_plot.empty: return
    
    # 获取全局极值，以确保Y轴可以包容所有的 Mint 和 Transfer 线
    max_date = df_plot[[m_sol, m_ondo, t_sol, t_ondo]].max().max()
    if pd.isna(max_date): max_date = pd.Timestamp.now()
    top_date = max_date + pd.Timedelta(days=60)
    
    min_y = df_plot[[m_sol, m_ondo, t_sol, t_ondo]].min().min()
    if pd.isna(min_y): min_y = top_date - pd.Timedelta(days=100)
    
    # 仍旧依靠 Mint 来切分左右子图
    ser_sol_m = df_plot[m_sol].fillna(top_date)
    ser_ondo_m = df_plot[m_ondo].fillna(top_date)
    mask_before = ser_sol_m <= ser_ondo_m 
    
    # 按图3完全一致的排序规则排序
    df_left = df_plot[mask_before].copy().sort_values(by=[m_sol, m_ondo], na_position='last').reset_index(drop=True)
    df_right = df_plot[~mask_before].copy().sort_values(by=[m_ondo, m_sol], na_position='last').reset_index(drop=True)
    
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(24, 8))
    
    def draw_overlay_subplot(ax, df_sub, sort_desc):
        if df_sub.empty:
            ax.text(0.5, 0.5, 'No Tokens matching this criteria', ha='center', va='center', fontsize=12)
            ax.axis('off')
            return
            
        x = np.arange(len(df_sub))
        
        # 获取 Mint & Transfer 数据
        y_m_sol = df_sub[m_sol].fillna(top_date)
        y_m_ondo = df_sub[m_ondo].fillna(top_date)
        y_t_sol = df_sub[t_sol].fillna(top_date)
        y_t_ondo = df_sub[t_ondo].fillna(top_date)
        
        # 实线：Mint 数据
        ax.plot(x, y_m_sol, label="Mint xstock (sol)", color='#1f77b4', linewidth=2.5, drawstyle='steps-mid', linestyle='-')
        ax.plot(x, y_m_ondo, label="Mint ondo(eth)", color='#ff7f0e', linewidth=2.5, drawstyle='steps-mid', linestyle='-')
        
        # 虚线：Transfer 数据 (颜色严格对应)
        ax.plot(x, y_t_sol, label="Transfer xstock (sol)", color='#1f77b4', linewidth=2.0, drawstyle='steps-mid', linestyle='--')
        ax.plot(x, y_t_ondo, label="Transfer ondo(eth)", color='#ff7f0e', linewidth=2.0, drawstyle='steps-mid', linestyle='--')
        
        ax.axhline(y=top_date, color='grey', linestyle='--', alpha=0.5)
        ax.text(0, top_date + pd.Timedelta(days=2), 'Never Listed', color='grey', verticalalignment='bottom')
        
        ax.set_xticks(x)
        ax.set_xticklabels(df_sub['stock_name'], rotation=90, fontsize=9)
        ax.set_xlim(-1, len(df_sub))
        ax.set_ylim(min_y - pd.Timedelta(days=15), top_date + pd.Timedelta(days=20))
        
        ax.set_title(sort_desc, fontsize=12, fontweight='bold')
        ax.set_ylabel('Timeline')
        ax.legend(loc='lower right')
        
    draw_overlay_subplot(ax1, df_left, "Tokens: Mint sol <= ondo")
    draw_overlay_subplot(ax2, df_right, "Tokens: Mint sol > ondo")
    
    fig.suptitle(title, fontsize=16, fontweight='bold')
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()


def main():
    args = parse_args()
    os.makedirs(args.out_dir, exist_ok=True)

    ondo_df = process_ondo_data(args.ondo_csv)
    
    prev_df = pd.read_excel(args.prev_xlsx)
    prev_df['stock_name'] = prev_df['token_name'].astype(str).str.replace(r'x$', '', regex=True)
        
    merged_df = pd.merge(prev_df, ondo_df, on='stock_name', how='left')
    merged_df.to_excel(args.out_xlsx, index=False)
    print(f"Merged data exported to {args.out_xlsx}")

    # ================= 4. 绘图环节 =================
    mint_cols = [c for c in merged_df.columns if 'first_mint' in c]
    transfer_cols = [c for c in merged_df.columns if 'first_transfer' in c]

    # 动态找到 sol 和 ondo 对应的确切列名
    mint_sol = next((c for c in mint_cols if 'sol' in c.lower()), None)
    mint_ondo = next((c for c in mint_cols if 'ondo' in c.lower()), None)
    transfer_sol = next((c for c in transfer_cols if 'sol' in c.lower()), None)
    transfer_ondo = next((c for c in transfer_cols if 'ondo' in c.lower()), None)

    # 【原图】：2张 (Mint三线、Transfer三线)
    if len(mint_cols) >= 3:
        plot_three_lines(merged_df, mint_cols, 'Original: First Mint Dates', os.path.join(args.out_dir, '0_old_mint_plot.png'))
    if len(transfer_cols) >= 3:
        plot_three_lines(merged_df, transfer_cols, 'Original: First Transfer Dates', os.path.join(args.out_dir, '0_old_transfer_plot.png'))
    
    # 【新图1/2】：双线图 (Mint两线, Transfer两线)
    if mint_sol and mint_ondo:
        plot_two_lines(merged_df, mint_sol, mint_ondo, 'First Mint: xstock(sol) vs ondo(eth)', os.path.join(args.out_dir, '1_new_mint_2lines.png'))
    if transfer_sol and transfer_ondo:
        plot_two_lines(merged_df, transfer_sol, transfer_ondo, 'First Transfer: xstock(sol) vs ondo(eth)', os.path.join(args.out_dir, '2_new_transfer_2lines.png'))
        
    # 【新图3/4】：拆分对比子图 1x2
    if mint_sol and mint_ondo:
        plot_split_subplots(merged_df, mint_sol, mint_ondo, 'First Mint Subplots (sol vs ondo)', os.path.join(args.out_dir, '3_new_mint_subplots.png'))
    if transfer_sol and transfer_ondo:
        plot_split_subplots(merged_df, transfer_sol, transfer_ondo, 'First Transfer Subplots (sol vs ondo)', os.path.join(args.out_dir, '4_new_transfer_subplots.png'))
        
    # 【新图5】：综合对比图 2x2
    if mint_sol and mint_ondo and transfer_sol and transfer_ondo:
        plot_combined_grid(merged_df, mint_sol, mint_ondo, transfer_sol, transfer_ondo, 
                           'Combined Mint & Transfer Analysis (sol vs ondo)', 
                           os.path.join(args.out_dir, '5_combined_2x2_subplots.png'))

    # 【新图6】：Mint为主轴（实线），并叠加Transfer（虚线）
    if mint_sol and mint_ondo and transfer_sol and transfer_ondo:
        plot_mint_with_transfer_overlay(merged_df, mint_sol, mint_ondo, transfer_sol, transfer_ondo,
                           'Mint (Solid) vs Transfer (Dashed) Subplots',
                           os.path.join(args.out_dir, '6_mint_transfer_overlay_subplots.png'))
        
    print(f"All plots successfully generated in {args.out_dir}/")

if __name__ == "__main__":
    main()
