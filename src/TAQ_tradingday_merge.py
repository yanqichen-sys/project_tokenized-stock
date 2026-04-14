from absl import app, flags
import polars as pl
import pandas_market_calendars as mcal
from pathlib import Path
import psutil
import time
import os
import gc
from treated_date import TradingDateProcessor
import utils

# Setup logging
script_name = Path(__file__).stem
logger = utils.setup_logging(script_name)

FLAGS = flags.FLAGS
flags.DEFINE_string('input_taq', r"data\raw\TAQ20240101_20251231.csv", 'Path to raw TAQ CSV file')
flags.DEFINE_string('input_robinhood', r"data\raw\robinhood-address_tic_blocktime.csv", 'Path to raw Robinhood CSV file')
flags.DEFINE_string('output_parquet', r"data\cleaned\taq_rbh_bd.parquet", 'Output Parquet')
flags.DEFINE_string('output_csv', r"data\cleaned\taq_rbh_bd.csv", 'Output CSV')

def get_memory_gb():
    return psutil.virtual_memory().available / (1024**3)

def main(argv):
    start_time = time.time()
    logger.info(f"Start available memory: {get_memory_gb():.2f} GB")

    input_taq = Path(FLAGS.input_taq)
    input_robinhood = Path(FLAGS.input_robinhood)
    output_parquet = Path(FLAGS.output_parquet)
    output_csv = Path(FLAGS.output_csv)

    # Clean existing output files
    if output_parquet.exists():
        try:
            os.remove(output_parquet)
        except Exception:
            pass

    # Process Robinhood data
    logger.info("Step 1: Processing Robinhood data with TradingDateProcessor...")
    
    date_processor = TradingDateProcessor(start_date='2020-01-01', end_date='2026-12-31')
    
    q_rh_base = (
        pl.scan_csv(input_robinhood)
        .rename({"ticker": "tic_raw","contract_address":"address_rbh"})
        .drop(["Name"], strict=False)
        .with_columns([
            pl.lit(1, dtype=pl.Int8).alias("tokenized"),
            pl.col("block_time")
            .str.strptime(pl.Datetime, format="%Y-%m-%d %H:%M:%S%.f UTC", strict=False)
            .dt.replace_time_zone("UTC")
            .dt.convert_time_zone("US/Eastern")
            .alias("block_time_et_rbh")
        ])
    )
    
    # Generate trading dates based on 4 PM ET cutoff
    q_rh_with_date = date_processor.process_column(
        lazy_df=q_rh_base,
        time_col_et="block_time_et_rbh",
        output_date_col="block_date_rbh"
    ).select("block_time_et_rbh","block_date_rbh","address_rbh","tic_raw")

    # Prepare join keys (small dataset, collect to memory)
    df_robinhood = q_rh_with_date.collect().with_columns([
        pl.col("tic_raw").str.to_lowercase().str.strip_chars().alias("tic_join"),
        pl.col("block_date_rbh").alias("date_join")
    ])

    logger.info(">>> Robinhood Data Preview (Check block_date):")
    logger.info(df_robinhood.select(["tic_raw", "block_time_et_rbh", "block_date_rbh", "tic_join"]).head(5))
    
    rh_tickers_set = set(df_robinhood["tic_join"].unique().to_list())
    logger.info(f"Robinhood Tickers Count: {len(rh_tickers_set)}")

    del q_rh_base, q_rh_with_date
    gc.collect()

    # Prepare trading calendar mapping for day index
    logger.info("Step 2: Preparing Day Index Map...")
    nyse = mcal.get_calendar('NYSE')
    schedule = nyse.schedule(start_date='2020-12-01', end_date='2027-12-31') 
    
    actual_trading_days = pl.DataFrame({
        "date": pl.Series(schedule.index).cast(pl.Date)
    }).with_row_index("idx")

    try:
        anchor_date = pl.date(2025, 1, 2)
        index_day0 = actual_trading_days.filter(pl.col("date") == anchor_date)["idx"].item()
    except:
        index_day0 = 0
    
    df_day_mapping = (
        actual_trading_days
        .with_columns((pl.col("idx").cast(pl.Int32) - index_day0).alias("day"))
        .select(["date", "day"])
    )

    # Configure TAQ data scan (keep all columns)
    logger.info("Step 3: Configuring TAQ Scan (Full Columns)...")

    # Read CSV header to build column mapping
    with open(input_taq, 'r') as f:
        header_row = f.readline().strip().split(',')
        original_cols = [h.strip('"').strip("'") for h in header_row]

    rename_map = {}
    for col in original_cols:
        col_lower = col.lower()
        if col_lower == 'date':
            rename_map[col] = 'date'
        else:
            rename_map[col] = col_lower

    q_taq = (
        pl.scan_csv(input_taq, low_memory=True, ignore_errors=True)
        .rename(rename_map)
        .with_columns([
            pl.col("sym_root").str.to_lowercase().str.strip_chars(),
            pl.col("date").str.to_date("%Y-%m-%d", strict=False),
            pl.when(pl.col("sym_suffix") != "")
                .then(pl.concat_str([pl.col("sym_root"), pl.lit("."), pl.col("sym_suffix")]))
                .otherwise(pl.col("sym_root"))
                .str.to_lowercase().str.strip_chars()
                .alias("tic")
        ])
        .with_columns([
            pl.col("date").dt.strftime("%a").alias("weekday")
        ])
        .filter(pl.col("date").is_not_null())
)

    # Safety check: verify ticker overlap
    logger.info("Step 4: Verifying Match Potential...")
    
    taq_sample = q_taq.select("tic").head(50000).collect()["tic"].unique().to_list()
    overlap = [t for t in taq_sample if t in rh_tickers_set]
    
    if len(overlap) == 0:
        logger.error("CRITICAL WARNING: No overlapping tickers found in sample!")
        logger.error(f"TAQ Sample: {taq_sample[:5]}")
        logger.error(f"RH Sample:  {list(rh_tickers_set)[:5]}")
        raise ValueError("Ticker mismatch detected.") 
    else:
        logger.info(f"SUCCESS: Found overlapping tickers: {overlap[:5]}...")

    # Execute joins and write output
    logger.info("Step 5: Executing Join & Streaming to Parquet...")

    q_with_days = q_taq.join(df_day_mapping.lazy(), on="date", how="left")
    
    # Join TAQ with Robinhood data
    q_merged = q_with_days.join(
        df_robinhood.lazy(),
        left_on=["tic"],
        right_on=["tic_join"],
        how="left"
    )


    # Write Parquet with conservative row group size
    q_merged.sink_parquet(
        output_parquet,
        compression="snappy",
        row_group_size=20_000 
    )

    # Convert to CSV
    logger.info("Step 6: Verifying Results & Converting to CSV...")
    
    lf_check = pl.scan_parquet(output_parquet)
    stats = lf_check.select([
        pl.len().alias("total"),
        pl.col("block_date_rbh").is_not_null().sum().alias("matched_rows")
    ]).collect()
    
    matched = stats["matched_rows"][0]
    logger.info(f"Total Rows: {stats['total'][0]:,}")
    logger.info(f"Matched Rows (with Robinhood data): {matched:,}")

    if matched > 0:
        logger.info("Matches confirmed. Writing CSV...")
        try:
            lf_check.sink_csv(output_csv)
            logger.info(f"CSV successfully written to: {output_csv}")
        except Exception as e:
            logger.error(f"Failed to write CSV (Disk Full?): {e}")
    else:
        logger.error("Still 0 matches. Please check the Ticker sample logs above.")

    logger.info(f"Job Done. Time: {(time.time()-start_time)/60:.2f} min")

if __name__ == "__main__":
    app.run(main)
