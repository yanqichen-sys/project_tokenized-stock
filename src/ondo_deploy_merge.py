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
flags.DEFINE_string('input_ondo_deployment', r"data\raw\ondo_v2_20251214_174749 (Complete).csv", 'Path to raw Robinhood deployment CSV file (Right Table)')
flags.DEFINE_string('ondo_tic_address',r"data\raw\ondo_tic_address.csv",'ondo tic_address')
flags.DEFINE_string('output_parquet', r"data\cleaned\taq_rbh_ondo.parquet", 'Output Parquet')
flags.DEFINE_string('output_csv', r"data\cleaned\taq_rbh_ondo.csv", 'Output CSV')

def main(argv):
    start_time = time.time()
    
    input_parquet = Path(FLAGS.input_parquet)
    input_deployment = Path(FLAGS.input_ondo_deployment)
    input_tic_address = Path(FLAGS.ondo_tic_address)
    output_parquet = Path(FLAGS.output_parquet)
    output_csv = Path(FLAGS.output_csv)

    # Clean existing output files
    if output_parquet.exists():
        try:
            os.remove(output_parquet)
        except Exception:
            pass

    # ---------------------------------------------------------
    # Step 1: Process Deployment Data (The Small Table)
    # ---------------------------------------------------------
    logger.info("Step 1: Processing Contract Deployments data...")
    
    # Initialize Date Processor
    date_processor = TradingDateProcessor(start_date='2020-01-01', end_date='2026-12-31')

    # Load and Pre-process Timezone
    # Note: strptime format usually needs adjustment based on actual data. 
    # Assuming standard ISO-like or common format. strict=False allows inference.
    q_deploy_base = (
        pl.scan_csv(input_deployment)
        .select(["contract_address", "datetime"]) # Keep only required columns
        .with_columns([
            # 1. Clean Contract Address for Joining (lowercase + strip)
            pl.col("contract_address").str.to_lowercase().str.strip_chars().alias("address_ondo"),
            pl.lit(1, dtype=pl.Int8).alias("tokenized_ondo"),

            # 2. Timezone Conversion: String -> Beijing Time -> ET
            pl.col("datetime")
            .str.to_datetime(strict=False) # Parse string to naive datetime
            .dt.replace_time_zone("Asia/Shanghai") # Assign Beijing Time
            .dt.convert_time_zone("US/Eastern")    # Convert to ET
            .alias("deploy_time_et_ondo")
        ])
        .select("address_ondo","deploy_time_et_ondo")
    )
    


    # Generate Trading Date (deploy_date)
    # This calls the helper function which handles the 16:00 ET logic
    q_deploy_with_date = date_processor.process_column(
        lazy_df=q_deploy_base,
        time_col_et="deploy_time_et_ondo",
        output_date_col="deploy_date_ondo"
    ).select("deploy_time_et_ondo","deploy_date_ondo","address_ondo")


    ondo_tic_address = (
        pl.scan_csv(input_tic_address)
        .with_columns([
            # 1. Clean Contract Address for Joining (lowercase + strip)
            pl.col("token_address").str.to_lowercase().str.strip_chars().alias("address_ondo"),
            pl.col("stock_ticker").str.to_lowercase().str.strip_chars().alias("tic")
        ])
        .select("address_ondo","tic")
    )

    q_deploy = (
        q_deploy_with_date
        .join(
            ondo_tic_address.lazy(),
            on="address_ondo",
            how="left"
        )
    )



    # Collect the small table into memory to optimize the Join later
    # (Broadcasting a small table against a large table is efficient)
    logger.info("Collecting Deployment metadata into memory...")
    df_deploy = q_deploy.collect()
    
    logger.info(f"Deployment Data Preview:\n{df_deploy.head(5)}")
    logger.info(f"Total Deployment Records: {len(df_deploy)}")

    # Clean up intermediate objects
    del q_deploy_base, q_deploy
    gc.collect()

    # ---------------------------------------------------------
    # Step 2: Stream Large Parquet and Merge
    # ---------------------------------------------------------
    logger.info("Step 2: Scanning Large Parquet File...")

    q_main = pl.scan_parquet(input_parquet)


    # Perform Left Join
    # We maintain the Main Table (Left) structure and attach Deployment info (Right)
    logger.info("Step 3: Configuring Join (Left Join on contract_address_rbh)...")
    
    q_merged = (
        q_main
        .join(
            df_deploy.lazy(),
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
        pl.col("deploy_time_et_rbh").is_not_null().sum().alias("matched_rows")
    ]).collect()

    total_rows = stats["total_rows"][0]
    matched_rows = stats["matched_rows"][0]
    
    logger.info(f"Total Rows in Result: {total_rows:,}")
    logger.info(f"Rows with Deployment Info matched: {matched_rows:,}")
    
    if matched_rows == 0:
        logger.warning("WARNING: 0 matches found! Please check if contract_address_rbh formats align.")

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