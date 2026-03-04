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
flags.DEFINE_string('input_parquet', r"data\cleaned\taq_rbh_bd.parquet", 'Path to taq_robinhood parquet file (Left Table)')
flags.DEFINE_string('input_rbh_deployment', r"data\raw\contract_deployments_20251229_032525.csv", 'Path to raw Robinhood deployment CSV file (Right Table)')
flags.DEFINE_string('output_parquet', r"data\cleaned\taq_rbh_bd_dd.parquet", 'Output Parquet')
flags.DEFINE_string('output_csv', r"data\cleaned\taq_rbh_bd_dd.csv", 'Output CSV')

def main(argv):
    start_time = time.time()
    
    input_parquet = Path(FLAGS.input_parquet)
    input_deployment = Path(FLAGS.input_rbh_deployment)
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
        .rename({"contract_address":"address_rbh"})
        .with_columns([
            # 1. Clean Contract Address for Joining (lowercase + strip)
            pl.col("address_rbh").str.to_lowercase().str.strip_chars(),
            
            # 2. Timezone Conversion: String -> Beijing Time -> ET
            pl.col("datetime")
            .str.to_datetime(strict=False) # Parse string to naive datetime
            .dt.replace_time_zone("Asia/Shanghai") # Assign Beijing Time
            .dt.convert_time_zone("US/Eastern")    # Convert to ET
            .alias("deploy_time_et_rbh")
        ])
    )

    # Generate Trading Date (deploy_date)
    # This calls the helper function which handles the 16:00 ET logic
    q_deploy_with_date = date_processor.process_column(
        lazy_df=q_deploy_base,
        time_col_et="deploy_time_et_rbh",
        output_date_col="deploy_date_rbh"
    ).select("deploy_time_et_rbh","deploy_date_rbh","address_rbh")

    # Collect the small table into memory to optimize the Join later
    # (Broadcasting a small table against a large table is efficient)
    logger.info("Collecting Deployment metadata into memory...")
    df_deploy = q_deploy_with_date.collect()
    
    logger.info(f"Deployment Data Preview:\n{df_deploy.head(5)}")
    logger.info(f"Total Deployment Records: {len(df_deploy)}")

    # Clean up intermediate objects
    del q_deploy_base, q_deploy_with_date
    gc.collect()

    # ---------------------------------------------------------
    # Step 2: Stream Large Parquet and Merge
    # ---------------------------------------------------------
    logger.info("Step 2: Scanning Large Parquet File...")

    q_main = pl.scan_parquet(input_parquet)

    # Ideally, we should ensure the join key in the main table is also cleaned
    # Assuming 'contract_address' exists in the large parquet
    if "address_rbh" not in q_main.collect_schema().names():
        logger.error("Column 'address_rbh' not found in input parquet!")
        sys.exit(1)

    # Perform Left Join
    # We maintain the Main Table (Left) structure and attach Deployment info (Right)
    logger.info("Step 3: Configuring Join (Left Join on contract_address)...")
    
    q_merged = (
        q_main
        .with_columns(
            pl.col("address_rbh").str.to_lowercase().str.strip_chars() # Ensure matchable key
        )
        .join(
            df_deploy.lazy(),
            on="address_rbh",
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
        pl.col("deploy_date_rbh").is_not_null().sum().alias("matched_rows")
    ]).collect()

    total_rows = stats["total_rows"][0]
    matched_rows = stats["matched_rows"][0]
    
    logger.info(f"Total Rows in Result: {total_rows:,}")
    logger.info(f"Rows with Deployment Info matched: {matched_rows:,}")
    
    if matched_rows == 0:
        logger.warning("WARNING: 0 matches found! Please check if address_rbh formats align.")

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