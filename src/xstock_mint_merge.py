from absl import app, flags
import polars as pl
from pathlib import Path
import os
import gc
import time
import sys
from treated_date import TradingDateProcessor
import utils

# Setup logging
script_name = Path(__file__).stem
logger = utils.setup_logging(script_name)

# Setup flags
FLAGS = flags.FLAGS
flags.DEFINE_string('input_parquet', r"data\cleaned\taq_rbh.parquet", 'Path to taq_robinhood parquet file (Left Table)')
flags.DEFINE_string('input_xst_mint', r"data\raw\xstock_mint_date.csv", 'Path to raw Robinhood mint CSV file (Right Table)')
flags.DEFINE_string('output_parquet', r"data\cleaned\taq_rbh_ondo_xst.parquet", 'Output Parquet')
flags.DEFINE_string('output_csv', r"data\cleaned\taq_rbh_ondo_xst.csv", 'Output CSV')

def main(argv):
    start_time = time.time()
    
    input_parquet = Path(FLAGS.input_parquet)
    input_mint = Path(FLAGS.input_xst_mint)
    output_parquet = Path(FLAGS.output_parquet)
    output_csv = Path(FLAGS.output_csv)

    # Clean existing output files
    if output_parquet.exists():
        try:
            os.remove(output_parquet)
        except Exception:
            pass

    # ---------------------------------------------------------
    # Step 1: Process mint Data (The Small Table)
    # ---------------------------------------------------------
    logger.info("Step 1: Processing Contract mints data...")
    
    # Initialize Date Processor
    date_processor = TradingDateProcessor(start_date='2020-01-01', end_date='2026-12-31')

    # Load and Pre-process Timezone
    # Note: strptime format usually needs adjustment based on actual data. 
    # Assuming standard ISO-like or common format. strict=False allows inference.
    q_mint_base = (
        pl.scan_csv(input_mint)
        .select(["token_mint_address", "first_mint_time","symbol"]) # Keep only required columns
        .with_columns([
            # 1. Clean Contract Address for Joining (lowercase + strip)
            pl.col("token_mint_address").str.to_lowercase().str.strip_chars().alias("address_xst"),

            # 2. Timezone Conversion: String -> Beijing Time -> ET
            pl.col("first_mint_time")
                .str.to_datetime(format="%Y-%m-%d %H:%M:%S%.f UTC", time_zone="UTC")
                .dt.convert_time_zone("US/Eastern")
                .alias("mint_time_et_xst"),

            pl.col("symbol") 
                .str.to_lowercase()
                .str.strip_chars()
                .str.slice(0, pl.col("symbol").str.len_chars() - 1)
                .alias("tic")
        ])
        .select("address_xst","mint_time_et_xst","tic")
    )
    df_mint_base = q_mint_base.collect()
    logger.info(f"Data Preview:\n{df_mint_base.head(20)}")


    # Generate Trading Date (mint_date)
    # This calls the helper function which handles the 16:00 ET logic
    q_mint_with_date = date_processor.process_column(
        lazy_df=q_mint_base,
        time_col_et="mint_time_et_xst",
        output_date_col="mint_date_xst"
    ).select("mint_time_et_xst","mint_date_xst","address_xst","tic")



    # Collect the small table into memory to optimize the Join later
    # (Broadcasting a small table against a large table is efficient)
    logger.info("Collecting mint metadata into memory...")
    df_mint = q_mint_with_date.collect()
    
    logger.info(f"mint Data Preview:\n{df_mint.head(5)}")
    logger.info(f"Total mint Records: {len(df_mint)}")

    # Clean up intermediate objects
    del q_mint_base, q_mint_with_date
    gc.collect()

    # ---------------------------------------------------------
    # Step 2: Stream Large Parquet and Merge
    # ---------------------------------------------------------
    logger.info("Step 2: Scanning Large Parquet File...")

    q_main = pl.scan_parquet(input_parquet)


    # Perform Left Join
    # We maintain the Main Table (Left) structure and attach mint info (Right)
    logger.info("Step 3: Configuring Join (Left Join on contract_address_xst)...")
    
    q_merged = (
        q_main
        .join(
            df_mint.lazy(),
            on="tic",
            how="left"
        )
    )

    # ---------------------------------------------------------
    # Step 4: Write Output
    # ---------------------------------------------------------
    logger.info("Step 4: Streaming result to Parquet...")
    
    # Write Parquet (Streaming is crucial for 5GB+ files)
    q_merged.sink_parquet(
        output_parquet,
        compression="snappy",
        row_group_size=20_000
    )
    logger.info(f"Parquet written to: {output_parquet}")

    # ---------------------------------------------------------
    # Step 5: Verify and Write CSV
    # ---------------------------------------------------------
    logger.info("Step 5: Verifying match stats...")
    
    lf_check = pl.scan_parquet(output_parquet)
    
    # Calculate stats efficiently
    stats = lf_check.select([
        pl.len().alias("total_rows"),
        pl.col("mint_time_et_xst").is_not_null().sum().alias("matched_rows")
    ]).collect()

    total_rows = stats["total_rows"][0]
    matched_rows = stats["matched_rows"][0]
    
    logger.info(f"Total Rows in Result: {total_rows:,}")
    logger.info(f"Rows with mint Info matched: {matched_rows:,}")
    
    if matched_rows == 0:
        logger.warning("WARNING: 0 matches found! Please check if contract_address_xst formats align.")

    logger.info("Step 6: Streaming result to CSV (This may take a while)...")
    try:
        # Re-scan the output parquet to sink to CSV (cleaner memory usage)
        pl.scan_parquet(output_parquet).sink_csv(output_csv)
        logger.info(f"CSV successfully written to: {output_csv}")
    except Exception as e:
        logger.error(f"Failed to write CSV: {e}")

    logger.info(f"Job Done. Time: {(time.time()-start_time)/60:.2f} min")

if __name__ == "__main__":
    app.run(main)