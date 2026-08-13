from absl import app, flags
import pandas as pd
import numpy as np
from pathlib import Path
import os
import gc
import time
import logging
import matplotlib.pyplot as plt
import seaborn as sns
import networkx as nx

# Setup logging (参考附件规范)
def setup_logging(name):
    logger = logging.getLogger(name)
    if not logger.handlers:
        logger.setLevel(logging.INFO)
        handler = logging.StreamHandler()
        formatter = logging.Formatter('%(asctime)s - %(name)s - %(levelname)s - %(message)s')
        handler.setFormatter(formatter)
        logger.addHandler(handler)
    return logger

script_name = Path(__file__).stem
logger = setup_logging(script_name)

# Setup flags (参考附件规范)
FLAGS = flags.FLAGS
flags.DEFINE_string('input_excel', 'AAPL_slice_2.csv', 'Path to raw excel file')
flags.DEFINE_string('output_excel', 'address_stats_summary.xlsx', 'Output Excel for Task 1')
flags.DEFINE_integer('top_n_count', 10, 'Top N addresses for Count Network Graph')
flags.DEFINE_integer('top_n_volume', 10, 'Top N addresses for Volume Network Graph')
flags.DEFINE_string('output_dir', 'output_plots', 'Directory to save output plots')

def plot_histograms(df_stats, out_dir):
    """(2) 画频数分布图"""
    logger.info("Plotting frequency distributions...")
    fig, axes = plt.subplots(2, 2, figsize=(15, 10))
    
    # 由于区块链数据存在长尾分布(幂律分布)，使用对数刻度会更清晰
    sns.histplot(df_stats['from_count'], bins=50, log_scale=(False, True), ax=axes[0, 0], color='blue')
    axes[0, 0].set_title('Distribution of from_address Count (Log Scale)')
    
    sns.histplot(df_stats['to_count'], bins=50, log_scale=(False, True), ax=axes[0, 1], color='green')
    axes[0, 1].set_title('Distribution of to_address Count (Log Scale)')
    
    sns.histplot(df_stats['total_count'], bins=50, log_scale=(False, True), ax=axes[1, 0], color='purple')
    axes[1, 0].set_title('Distribution of Total Count (Log Scale)')
    
    # Volume 可能包含极小值，加上极小常数避免 log(0)
    sns.histplot(df_stats['total_volume'] + 1e-6, bins=50, log_scale=(True, True), ax=axes[1, 1], color='orange')
    axes[1, 1].set_title('Distribution of Total Volume (Log Scale)')
    
    plt.tight_layout()
    plot_path = out_dir / 'frequency_distributions.png'
    plt.savefig(plot_path)
    plt.close()
    logger.info(f"Distributions plotted and saved to: {plot_path}")

def draw_network_graph(df_edges, top_addresses, weight_col, title, out_path):
    """(3) & (4) 绘制前N个账户及'Other'的节点关系图"""
    logger.info(f"Drawing network graph: {title}")
    
    # 映射地址：不在 Top N 中的地址均标记为 'Other'
    df_net = df_edges.copy()
    df_net['from_mapped'] = df_net['from_address'].apply(lambda x: x if x in top_addresses else 'Other')
    df_net['to_mapped'] = df_net['to_address'].apply(lambda x: x if x in top_addresses else 'Other')
    
    # 聚合双向连接的权重（合并属于 'Other' 的边）
    df_grouped = df_net.groupby(['from_mapped', 'to_mapped'])[weight_col].sum().reset_index()
    
    # 为了避免 Other 到 Other 自身的边干扰关键节点关系，可以选择剔除 (可选)
    df_grouped = df_grouped[~((df_grouped['from_mapped'] == 'Other') & (df_grouped['to_mapped'] == 'Other'))]
    
    # 构建有向图
    G = nx.DiGraph()
    for _, row in df_grouped.iterrows():
        if row[weight_col] > 0:
            G.add_edge(row['from_mapped'], row['to_mapped'], weight=row[weight_col])
            
    # 计算箭头的动态粗细 (防止极值导致图形崩溃，采用对数或归一化缩放)
    weights = [G[u][v]['weight'] for u, v in G.edges()]
    max_weight = max(weights) if weights else 1
    # 基础粗细 0.5，最大粗细 5.0
    scaled_widths = [0.5 + 4.5 * (w / max_weight) for w in weights]
    
    # 设置节点颜色，Other 节点标为灰色，其余标为浅蓝色
    node_colors = ['lightgrey' if node == 'Other' else 'skyblue' for node in G.nodes()]
    
    plt.figure(figsize=(12, 12))
    # 采用 k-core 或 spring 布局
    pos = nx.spring_layout(G, k=1.5, seed=42) 
    
    # 画图：双箭头会在 DiGraph 中自动按方向绘制
    nx.draw_networkx_nodes(G, pos, node_size=1500, node_color=node_colors, alpha=0.9)
    nx.draw_networkx_edges(G, pos, edge_color='gray', 
                           width=scaled_widths, 
                           arrowsize=15, 
                           connectionstyle='arc3,rad=0.1') # 曲线连接，避免双向直线重叠
    
    # 截断长地址以便于显示标签
    labels = {n: (n[:6]+'..'+n[-4:] if n != 'Other' else n) for n in G.nodes()}
    nx.draw_networkx_labels(G, pos, labels=labels, font_size=10, font_weight='bold')
    
    plt.title(title, fontsize=16)
    plt.axis('off')
    plt.tight_layout()
    plt.savefig(out_path, dpi=300)
    plt.close()
    logger.info(f"Network graph saved to: {out_path}")

def main(argv):
    start_time = time.time() # 参考附件记录开始时间
    
    input_excel = Path(FLAGS.input_excel)
    output_excel = Path(FLAGS.output_excel)
    out_dir = Path(FLAGS.output_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    
    logger.info(f"Reading Input File: {input_excel}")
    # 读取原始数据
    df = pd.read_csv(input_excel)
    
    # ---------------------------------------------------------
    # (1) 计算次数与总 volume
    # ---------------------------------------------------------
    logger.info("Step 1: Calculating address statistics...")
    
    # 从 from_address 角度统计
    df_from = df.groupby('from_address').agg(
        from_count=('transaction_hash', 'count'),
        from_volume=('volume', 'sum')
    ).reset_index().rename(columns={'from_address': 'address'})
    
    # 从 to_address 角度统计
    df_to = df.groupby('to_address').agg(
        to_count=('transaction_hash', 'count'),
        to_volume=('volume', 'sum')
    ).reset_index().rename(columns={'to_address': 'address'})
    
    # 聚合所有出现的地址
    df_stats = pd.merge(df_from, df_to, on='address', how='outer').fillna(0)
    df_stats['total_count'] = df_stats['from_count'] + df_stats['to_count']
    df_stats['total_volume'] = df_stats['from_volume'] + df_stats['to_volume']
    
    # 导出到新的 Excel
    df_stats.sort_values(by='total_count', ascending=False).to_excel(output_excel, index=False)
    logger.info(f"Step 1 Done. Stats saved to: {output_excel}")
    
    # ---------------------------------------------------------
    # (2) 画频数分布图
    # ---------------------------------------------------------
    logger.info("Step 2: Plotting distributions...")
    plot_histograms(df_stats, out_dir)
    
    # ---------------------------------------------------------
    # (3) 画关系网络图 (基于 Top N 交易次数)
    # ---------------------------------------------------------
    logger.info("Step 3: Preparing Network by Count...")
    # 提取原始边列表，统计两个节点间的双向 count 和 volume
    df_edges = df.groupby(['from_address', 'to_address']).agg(
        edge_count=('transaction_hash', 'count'),
        edge_volume=('volume', 'sum')
    ).reset_index()
    
    top_n_count_addrs = set(df_stats.nlargest(FLAGS.top_n_count, 'total_count')['address'])
    draw_network_graph(
        df_edges=df_edges, 
        top_addresses=top_n_count_addrs, 
        weight_col='edge_count', 
        title=f'Network Graph (Top {FLAGS.top_n_count} by Transaction Count)', 
        out_path=out_dir / f'network_top_{FLAGS.top_n_count}_count.png'
    )
    
    # ---------------------------------------------------------
    # (4) 画关系网络图 (基于 Top N 交易Volume)
    # ---------------------------------------------------------
    logger.info("Step 4: Preparing Network by Volume...")
    top_n_vol_addrs = set(df_stats.nlargest(FLAGS.top_n_volume, 'total_volume')['address'])
    draw_network_graph(
        df_edges=df_edges, 
        top_addresses=top_n_vol_addrs, 
        weight_col='edge_volume', 
        title=f'Network Graph (Top {FLAGS.top_n_volume} by Transaction Volume)', 
        out_path=out_dir / f'network_top_{FLAGS.top_n_volume}_volume.png'
    )

    # 清理内存 (参考附件规范)
    del df, df_stats, df_edges
    gc.collect()

    logger.info(f"Job Done. Time: {(time.time()-start_time)/60:.2f} min") # 参考附件耗时输出

if __name__ == "__main__":
    app.run(main)